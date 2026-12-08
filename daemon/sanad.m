// sanad daemon (sanadd) -- proof of the first loop of سند.
// Comes up at boot from launchd, stays up, reports the frontmost app, and
// posts one local notification.
//
// Frontmost technique: BackBoard's application states, the route that answers
// on RootHide (SpringBoard's SBSCopyFrontmostApplicationDisplayIdentifier
// returns NULL to a root daemon). Same approach as regulad/frontmost.
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <signal.h>
#import <sys/sysctl.h>
#import <sys/time.h>
#import <unistd.h>

#define SANAD_DIR "/var/mobile/sanad"
#define LOG_PATH SANAD_DIR "/sanad.log"
#define STATE_PATH SANAD_DIR "/state.json"
#define BOOT_PATH SANAD_DIR "/boot.json"
#define LOG_MAX (256 * 1024)

typedef id (*id_call)(id, SEL);
typedef id (*id_call_obj)(id, SEL, id);
typedef NSUInteger (*u_call_obj)(id, SEL, id);

static volatile int gRun = 1;
static void on_term(int s) { (void)s; gRun = 0; }

static void logf_(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"%@ sanadd[%d] %@\n", [df stringFromDate:[NSDate date]], getpid(), msg];
    fprintf(stderr, "%s", line.UTF8String);
    FILE *f = fopen(LOG_PATH, "a");
    if (f) { fputs(line.UTF8String, f); fclose(f); }
}

static void rotate_log(void) {
    NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:@LOG_PATH error:nil];
    if (a && [a fileSize] > LOG_MAX) {
        [[NSFileManager defaultManager] removeItemAtPath:@LOG_PATH error:nil];
    }
}

static void write_json(NSString *path, NSDictionary *obj) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingPrettyPrinted error:nil];
    [d writeToFile:path atomically:YES];
}

static double boot_time(void) {
    struct timeval tv; size_t len = sizeof(tv);
    int mib[2] = {CTL_KERN, KERN_BOOTTIME};
    if (sysctl(mib, 2, &tv, &len, NULL, 0) != 0) return 0;
    return (double)tv.tv_sec;
}

// ---- frontmost -------------------------------------------------------------

static void load_private_frameworks(void) {
    dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_LAZY);
    dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_LAZY);
}

static NSDictionary<NSString *, id> *installed_apps(void) {
    Class ws = NSClassFromString(@"LSApplicationWorkspace");
    if (!ws) return @{};
    id w = ((id_call)objc_msgSend)(ws, @selector(defaultWorkspace));
    NSArray *proxies = ((id_call)objc_msgSend)(w, @selector(allInstalledApplications));
    NSMutableDictionary *apps = [NSMutableDictionary dictionary];
    for (id p in proxies) {
        NSString *bid = ((id_call)objc_msgSend)(p, @selector(applicationIdentifier));
        if (bid) apps[bid] = p;
    }
    return apps;
}

static NSString *frontmost_from_backboard(NSDictionary *apps, NSString **route) {
    Class mon = NSClassFromString(@"BKSApplicationStateMonitor");
    if (!mon) { if (route) *route = @"none"; return nil; }
    id m = [[mon alloc] init];
    NSString *found = nil;
    for (NSString *bid in apps) {
        NSUInteger st = ((u_call_obj)objc_msgSend)(m, @selector(applicationStateForApplication:), bid);
        if (st & (1 << 3)) { found = bid; break; }
    }
    ((id_call)objc_msgSend)(m, @selector(invalidate));
    if (route) *route = found ? @"backboard" : @"backboard-none";
    return found;
}

static NSString *frontmost_from_springboard(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    if (!h) return nil;
    CFStringRef (*fn)(void) = (CFStringRef (*)(void))dlsym(h, "SBSCopyFrontmostApplicationDisplayIdentifier");
    if (!fn) return nil;
    CFStringRef s = fn();
    return s ? (__bridge_transfer NSString *)s : nil;
}

static NSDictionary *frontmost_now(void) {
    NSDictionary *apps = installed_apps();
    NSString *route = nil;
    NSString *bid = frontmost_from_springboard();
    if (bid) route = @"springboard";
    if (!bid) bid = frontmost_from_backboard(apps, &route);
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"route"] = route ?: @"none";
    out[@"installed"] = @(apps.count);
    if (bid) {
        out[@"bundleId"] = bid;
        id proxy = apps[bid];
        if (proxy) {
            NSString *name = ((id_call)objc_msgSend)(proxy, @selector(localizedName));
            if (name.length) out[@"name"] = name;
        }
    }
    return out;
}

// ---- notification ----------------------------------------------------------

static NSString *gNotifyRoute = @"none";

static void post_un_notification(NSString *title, NSString *body) {
    Class c = NSClassFromString(@"UNUserNotificationCenter");
    if (!c) return;
    id center = ((id_call)objc_msgSend)(c, @selector(currentNotificationCenter));
    if (!center) return;

    __block BOOL done = NO;
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s) {
        logf_(@"notification settings status=%ld", (long)s.authorizationStatus);
        if (s.authorizationStatus == UNAuthorizationStatusAuthorized ||
            s.authorizationStatus == UNAuthorizationStatusProvisional) {
            done = YES;
        }
    }];
    for (int i = 0; i < 30 && !done; i++) usleep(100000);

    if (!done) {
        __block BOOL asked = NO; __block BOOL granted = NO;
        [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
                             completionHandler:^(BOOL g, NSError *e) {
            granted = g; asked = YES;
            logf_(@"requestAuthorization granted=%d error=%@", g, e.localizedDescription ?: @"none");
        }];
        for (int i = 0; i < 60 && !asked; i++) usleep(100000);
        if (!granted) { logf_(@"UN route unavailable (not authorized)"); return; }
    }

    UNMutableNotificationContent *content = [UNMutableNotificationContent new];
    content.title = title;
    content.body = body;
    content.sound = [UNNotificationSound defaultSound];
    UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:
        [NSString stringWithFormat:@"sanad-%d", (int)[NSDate date].timeIntervalSince1970]
                                                                    content:content trigger:nil];
    __block BOOL added = NO; __block NSError *addErr = nil;
    [center addNotificationRequest:req withCompletionHandler:^(NSError *e) { addErr = e; added = YES; }];
    for (int i = 0; i < 50 && !added; i++) usleep(100000);
    if (added && !addErr) { gNotifyRoute = @"un"; logf_(@"notification posted via UNUserNotificationCenter"); }
    else logf_(@"UN add failed: %@", addErr.localizedDescription ?: @"timeout");
}

static void post_cf_notification(NSString *title, NSString *body) {
    // CFUserNotification is marked unavailable on iOS in the SDK but is present
    // in CoreFoundation at runtime and is the fallback every jailbreak tool
    // uses to put a system alert on screen. Everything is looked up at run time.
    typedef CFUserNotificationRef (*create_fn)(CFAllocatorRef, CFTimeInterval, CFOptionFlags, SInt32 *, CFDictionaryRef);
    create_fn create = (create_fn)dlsym(RTLD_DEFAULT, "CFUserNotificationCreate");
    CFStringRef *hdr = (CFStringRef *)dlsym(RTLD_DEFAULT, "kCFUserNotificationAlertHeaderKey");
    CFStringRef *msg = (CFStringRef *)dlsym(RTLD_DEFAULT, "kCFUserNotificationAlertMessageKey");
    CFStringRef *btn = (CFStringRef *)dlsym(RTLD_DEFAULT, "kCFUserNotificationDefaultButtonTitleKey");
    if (!create || !hdr || !msg) { logf_(@"CFUserNotification symbols missing"); return; }
    SInt32 err = 0;
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[(__bridge NSString *)*hdr] = title;
    d[(__bridge NSString *)*msg] = body;
    if (btn) d[(__bridge NSString *)*btn] = @"تمام";
    CFUserNotificationRef n = create(kCFAllocatorDefault, 0, 3, &err, (__bridge CFDictionaryRef)d);
    if (n) { gNotifyRoute = @"cf"; logf_(@"notification posted via CFUserNotification"); CFRelease(n); }
    else logf_(@"CFUserNotificationCreate failed err=%d", (int)err);
}

static void notify(NSString *title, NSString *body) {
    post_un_notification(title, body);
    if (![gNotifyRoute isEqualToString:@"un"]) post_cf_notification(title, body);
    write_json(@SANAD_DIR "/last-notification.json",
               @{ @"title": title, @"body": body, @"route": gNotifyRoute,
                  @"ts": @([[NSDate date] timeIntervalSince1970]) });
}

// ---- main ------------------------------------------------------------------

int main(int argc, char **argv) {
    @autoreleasepool {
        [[NSFileManager defaultManager] createDirectoryAtPath:@SANAD_DIR
                                 withIntermediateDirectories:YES attributes:nil error:nil];
        rotate_log();
        signal(SIGTERM, on_term);
        signal(SIGINT, on_term);
        signal(SIGHUP, on_term);

        load_private_frameworks();
        NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"embedded-none";
        logf_(@"start uid=%d euid=%d version=%@ boot=%.0f", getuid(), geteuid(), ver, boot_time());
        write_json(@BOOT_PATH, @{ @"ts": @([[NSDate date] timeIntervalSince1970]),
                                 @"pid": @(getpid()), @"uid": @(geteuid()),
                                 @"boot": @(boot_time()), @"version": ver });

        // first look at the frontmost app, so the boot notification can name it
        NSDictionary *first = frontmost_now();
        NSString *body = first[@"name"]
            ? [NSString stringWithFormat:@"أنا شغال. قدامك دلوقتي: %@", first[@"name"]]
            : @"أنا شغال ومستني أمرك.";
        notify(@"سند", body);

        NSMutableDictionary *last = [first mutableCopy];
        write_json(@STATE_PATH, last);

        while (gRun) {
            @autoreleasepool {
                NSDictionary *now = frontmost_now();
                if (![now[@"bundleId"] isEqual:last[@"bundleId"]]) {
                    logf_(@"frontmost %@ -> %@ (route=%@)", last[@"bundleId"] ?: @"-",
                          now[@"bundleId"] ?: @"-", now[@"route"]);
                    last = [now mutableCopy];
                    last[@"ts"] = @([[NSDate date] timeIntervalSince1970]);
                    write_json(@STATE_PATH, last);
                }
                for (int i = 0; i < 20 && gRun; i++) usleep(100000);
            }
        }
        logf_(@"exiting on signal");
        return 0;
    }
}
