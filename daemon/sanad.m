// sanad daemon (sanadd) -- proof of the first loop of سند.
// Comes up at boot from launchd, stays up, reports the frontmost app, and
// posts one local notification.
//
// Logging: every interesting thing goes through sanadlog.c as a JSONL record
// with a session id, the module and function, the payloads, the duration and a
// stack trace on failure. A bundle can be exported with one file and, once the
// handover is confirmed, the log is cleared down to a short rolling tail.
// See docs/debug-console-spec.md for the contract the tweak's panel reads.
//
// Frontmost technique: BackBoard's application states, the route that answers
// on RootHide (SpringBoard's SBSCopyFrontmostApplicationDisplayIdentifier
// returns NULL to a root daemon). Same approach as regulad/frontmost.
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <dirent.h>
#import <mach-o/dyld.h>
#import <fcntl.h>
#import <limits.h>
#import <signal.h>
#import <spawn.h>
#import <pwd.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import <sys/sysctl.h>
#import <sys/time.h>
#import <sys/utsname.h>
#import <unistd.h>
#include <stdlib.h>

#include "sanadlog.h"
#include "sanadrelay.h"
#include "sanadprobe_core.h"

#define SANAD_DIR "/var/mobile/sanad"
#define STATE_PATH SANAD_DIR "/state.json"
#define BOOT_PATH SANAD_DIR "/boot.json"
#define EXPORT_TRIGGER SANAD_DIR "/export-request"
#define HANDOVER_TRIGGER SANAD_DIR "/handover-ok"
/* touch the probe trigger and the daemon runs the probe itself, in-process,
 * and leaves the block in probe.txt where a mobile process can read it */
#define PROBE_TRIGGER SANAD_DIR "/run-probe"
#define PROBE_OUT SANAD_DIR "/probe.txt"
#define INBOX_DIR SANAD_DIR "/inbox"
#define OUT_DIR SANAD_DIR "/out"
#define DONE_DIR SANAD_DIR "/inbox/done"
#define MEDIA_DIR "/var/mobile/Media/sanad"

typedef id (*id_call)(id, SEL);
typedef id (*id_call_obj)(id, SEL, id);
typedef NSUInteger (*u_call_obj)(id, SEL, id);

static volatile int gRun = 1;
static volatile int gExport = 0;
static volatile int gHandover = 0;

static void on_term(int s) { (void)s; gRun = 0; }
static void on_usr1(int s) { (void)s; gExport = 1; }
static void on_usr2(int s) { (void)s; gHandover = 1; }

#define SLOG(lvl, op, ...)                                                       \
    sanad_log_write((lvl), "sanadd", __func__, (op), NULL, NULL, 0.0, "%s",      \
                    [[NSString stringWithFormat:__VA_ARGS__] UTF8String])

static double now_ms(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (double)tv.tv_sec * 1000.0 + (double)tv.tv_usec / 1000.0;
}

/* Serialises a dictionary for a log payload. The result is kept alive in a
 * small ring so the pointer stays valid while the record is written; several
 * payloads are live in one call. */
static NSString *gJsonRing[8];
static int gJsonRingIdx = 0;

static const char *json_of(id obj) {
    if (!obj) return NULL;
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    if (!d) return NULL;
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (!s) return NULL;
    @synchronized ([NSNull null]) {
        gJsonRing[gJsonRingIdx++ % 8] = s;
    }
    return s.UTF8String;
}

static NSString *device_string(void) {
    struct utsname u;
    char os[64] = "unknown";
    size_t len = sizeof os;
    sysctlbyname("kern.osversion", os, &len, NULL, 0);
    if (uname(&u) == 0)
        return [NSString stringWithFormat:@"%s %s %s", u.machine, u.release, os];
    return @"unknown";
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

/* The one action the remote helper may ask for, and only these bundle ids.
 * The helper checks the same list, so a mistake in either place is caught. */
static BOOL app_allowed(NSString *bid) {
    return [bid isEqualToString:@"net.whatsapp.WhatsApp"] ||
           [bid isEqualToString:@"com.google.ios.youtube"];
}

/* Launch through LaunchServices, which a platform-application daemon may use,
 * and fall back to SpringBoardServices if it refuses. */
int sanad_relay_open_app(const char *bundle);

static BOOL launch_app(NSString *bid) {
    Class ws = NSClassFromString(@"LSApplicationWorkspace");
    if (ws) {
        id w = ((id_call)objc_msgSend)(ws, @selector(defaultWorkspace));
        if ([w respondsToSelector:@selector(openApplicationWithBundleID:)]) {
            BOOL ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(w, @selector(openApplicationWithBundleID:), bid);
            if (ok) return YES;
        }
    }
    static int (*sbs_launch)(CFStringRef, Boolean) = NULL;
    static BOOL tried = NO;
    if (!tried) {
        tried = YES;
        void *h = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
        if (h) sbs_launch = dlsym(h, "SBSLaunchApplicationWithIdentifier");
    }
    if (sbs_launch) return sbs_launch((__bridge CFStringRef)bid, false) == 0;
    return NO;
}

/* The relay calls this from its own queue. Same allow-list, checked here again
 * so a message that got past the relay still cannot open anything else. */
int sanad_relay_open_app(const char *bundle) {
    if (!bundle || !*bundle) return 0;
    NSString *bid = [NSString stringWithUTF8String:bundle];
    if (!bid.length || !app_allowed(bid)) return 0;
    return launch_app(bid) ? 1 : 0;
}

/* A YouTube search. The scheme and the host are fixed here in the binary and
 * never come from a command, so this cannot become a general open_url: the only
 * thing that crosses is the query, already trimmed and length-checked by the
 * relay, and it is percent-encoded so it cannot add arguments of its own. */
int sanad_relay_open_youtube_search(const char *query) {
    if (!query || !*query) return 0;
    NSString *q = [NSString stringWithUTF8String:query];
    if (q.length == 0) return 0;
    NSMutableCharacterSet *set = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    /* keep the whole search term inside search_query= and nothing else */
    [set removeCharactersInString:@"&=?#+%;"];
    NSString *encoded = [q stringByAddingPercentEncodingWithAllowedCharacters:set];
    if (encoded.length == 0) return 0;
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
        @"https://www.youtube.com/results?search_query=%@", encoded]];
    if (!url) return 0;
    Class ws = NSClassFromString(@"LSApplicationWorkspace");
    if (!ws) return 0;
    id w = ((id_call)objc_msgSend)(ws, @selector(defaultWorkspace));
    if ([w respondsToSelector:@selector(openURL:withOptions:error:)]) {
        if (((BOOL (*)(id, SEL, id, id, void *))objc_msgSend)(w, @selector(openURL:withOptions:error:),
                                                              url, @{}, NULL))
            return 1;
    }
    if ([w respondsToSelector:@selector(openURL:withOptions:)]) {
        if (((BOOL (*)(id, SEL, id, id))objc_msgSend)(w, @selector(openURL:withOptions:), url, @{}))
            return 1;
    }
    if ([w respondsToSelector:@selector(openSensitiveURL:withOptions:error:)]) {
        if (((BOOL (*)(id, SEL, id, id, void *))objc_msgSend)(w, @selector(openSensitiveURL:withOptions:error:),
                                                              url, @{}, NULL))
            return 1;
    }
    return 0;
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

/* One poll, instrumented: duration in, payload out, and a failure record that
 * carries the state that made it fail. */
static NSDictionary *poll_frontmost(void) {
    double t0 = now_ms();
    NSDictionary *apps = installed_apps();
    NSDictionary *in = @{ @"installed": @(apps.count) };
    if (!apps.count) {
        sanad_error e = { "frontmost", 0, "LSApplicationWorkspace returned no applications" };
        sanad_log_failure("frontmost", "poll_frontmost", "frontmost.poll", json_of(in), NULL,
                          now_ms() - t0, &e, json_of(@{ @"route": @"none", @"installed": @0 }),
                          "no installed applications, cannot name the frontmost app");
        return @{ @"route": @"none", @"installed": @0 };
    }
    NSDictionary *out = frontmost_now();
    sanad_log_write(SANAD_LEVEL_DEBUG, "frontmost", "poll_frontmost", "frontmost.poll",
                    json_of(in), json_of(out), now_ms() - t0, "%s",
                    [[NSString stringWithFormat:@"poll route=%@ bundle=%@",
                      out[@"route"] ?: @"-", out[@"bundleId"] ?: @"-"] UTF8String]);
    return out;
}

// ---- notification ----------------------------------------------------------

static NSString *gNotifyRoute = @"none";

static void post_un_notification(NSString *title, NSString *body) {
    Class c = NSClassFromString(@"UNUserNotificationCenter");
    if (!c) {
        SLOG(SANAD_LEVEL_WARNING, "notify.un", @"UNUserNotificationCenter class missing");
        return;
    }
    id center = ((id_call)objc_msgSend)(c, @selector(currentNotificationCenter));
    if (!center) {
        SLOG(SANAD_LEVEL_WARNING, "notify.un", @"currentNotificationCenter returned nil");
        return;
    }

    __block BOOL done = NO;
    __block long status = -1;
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s) {
        status = (long)s.authorizationStatus;
        done = (s.authorizationStatus == UNAuthorizationStatusAuthorized ||
                s.authorizationStatus == UNAuthorizationStatusProvisional);
    }];
    for (int i = 0; i < 30 && status < 0; i++) usleep(100000);
    SLOG(SANAD_LEVEL_INFO, "notify.settings", @"notification authorization status=%ld", status);

    if (!done) {
        __block BOOL asked = NO; __block BOOL granted = NO; __block NSString *errDesc = nil;
        [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
                             completionHandler:^(BOOL g, NSError *e) {
            granted = g; asked = YES; errDesc = e.localizedDescription;
        }];
        for (int i = 0; i < 60 && !asked; i++) usleep(100000);
        if (!granted) {
            sanad_error e = { "notify", (int64_t)status, errDesc.UTF8String ?: "authorization not granted" };
            sanad_log_failure("notify", "post_un_notification", "notify.post", NULL, NULL, 0.0, &e,
                              json_of(@{ @"route": @"un", @"status": @(status) }),
                              "UN route unavailable, falling back to CFUserNotification");
            return;
        }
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
    if (added && !addErr) {
        gNotifyRoute = @"un";
        SLOG(SANAD_LEVEL_INFO, "notify.post", @"notification posted via UNUserNotificationCenter");
    } else {
        sanad_error e = { "notify", 0, addErr.localizedDescription.UTF8String ?: "timeout adding request" };
        sanad_log_failure("notify", "post_un_notification", "notify.post", NULL, NULL, 0.0, &e,
                          json_of(@{ @"route": @"un" }), "UN add failed");
    }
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
    if (!create || !hdr || !msg) {
        sanad_error e = { "notify", 0, "CFUserNotification symbols missing" };
        sanad_log_failure("notify", "post_cf_notification", "notify.post", NULL, NULL, 0.0, &e,
                          json_of(@{ @"create": @(create != NULL), @"header": @(hdr != NULL),
                                     @"message": @(msg != NULL) }),
                          "CFUserNotification unavailable, no notification route left");
        return;
    }
    SInt32 err = 0;
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[(__bridge NSString *)*hdr] = title;
    d[(__bridge NSString *)*msg] = body;
    if (btn) d[(__bridge NSString *)*btn] = @"تمام";
    CFUserNotificationRef n = create(kCFAllocatorDefault, 0, 3, &err, (__bridge CFDictionaryRef)d);
    if (n) {
        gNotifyRoute = @"cf";
        SLOG(SANAD_LEVEL_INFO, "notify.post", @"notification posted via CFUserNotification");
        CFRelease(n);
    } else {
        sanad_error e = { "notify", (int64_t)err, "CFUserNotificationCreate returned NULL" };
        sanad_log_failure("notify", "post_cf_notification", "notify.post", NULL, NULL, 0.0, &e,
                          json_of(@{ @"route": @"cf" }), "no notification route worked");
    }
}

static void notify(NSString *title, NSString *body) {
    double t0 = now_ms();
    post_un_notification(title, body);
    if (![gNotifyRoute isEqualToString:@"un"]) post_cf_notification(title, body);
    SLOG(SANAD_LEVEL_INFO, "notify.done", @"notified route=%@ dur=%.0fms", gNotifyRoute,
         now_ms() - t0);
    write_json(@SANAD_DIR "/last-notification.json",
               @{ @"title": title, @"body": body, @"route": gNotifyRoute,
                  @"ts": @([[NSDate date] timeIntervalSince1970]) });
}

// ---- log export and handover ----------------------------------------------

/* Copies the bundle somewhere a file manager can reach it without a terminal.
 * Best effort: the exports directory is the real home, this is the shortcut. */
static void mirror_bundle(NSString *bundle) {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:@MEDIA_DIR withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *dest = [@MEDIA_DIR stringByAppendingPathComponent:bundle.lastPathComponent];
    NSError *err = nil;
    if ([fm copyItemAtPath:bundle toPath:dest error:&err])
        SLOG(SANAD_LEVEL_INFO, "log.mirror", @"bundle mirrored to %@", dest);
    else
        SLOG(SANAD_LEVEL_WARNING, "log.mirror", @"mirror to %@ failed: %@", dest,
             err.localizedDescription ?: @"unknown");
}

static NSString *do_export(void) {
    char path[1024], sha[96];
    int rc = sanad_log_export_bundle(NULL, 0, path, sizeof path, sha, sizeof sha);
    if (rc != 0) {
        SLOG(SANAD_LEVEL_ERROR, "log.export", @"bundle export failed");
        return nil;
    }
    NSString *bundle = @(path);
    SLOG(SANAD_LEVEL_INFO, "log.export", @"bundle ready: %@", bundle);
    mirror_bundle(bundle);
    return bundle;
}

static BOOL do_handover(void) {
    int rc = sanad_log_confirm_handover(SANAD_TAIL_KEEP);
    if (rc == 0) {
        SLOG(SANAD_LEVEL_INFO, "log.handover", @"handover confirmed, log cleared");
        return YES;
    }
    SLOG(SANAD_LEVEL_WARNING, "log.handover", @"handover refused, log kept");
    return NO;
}

/* The app's side of the contract: one JSON command per file in inbox/, one
 * answer per file in out/, and the command moved into inbox/done/ afterwards.
 * Same loop iteration as the trigger files, nothing that can block. */
static void ensure_app_dirs(void) {
    mkdir(INBOX_DIR, 0755);
    mkdir(OUT_DIR, 0755);
    mkdir(DONE_DIR, 0755);
    /* postinst owns them, but the daemon makes sure on every start */
    struct passwd *pw = getpwnam("mobile");
    if (!pw) return;
    chown(INBOX_DIR, pw->pw_uid, pw->pw_gid);
    chown(OUT_DIR, pw->pw_uid, pw->pw_gid);
    chown(DONE_DIR, pw->pw_uid, pw->pw_gid);
    chmod(INBOX_DIR, 0755);
    chmod(OUT_DIR, 0755);
    chmod(DONE_DIR, 0755);
}

/* ---- the remote control folder -------------------------------------------
 * The helper runs as mobile, so control/ and everything in it belongs to
 * mobile. The postinst does that, but on this phone the deb comes through a
 * package manager and the chown does not always land, and when it does not the
 * app sees a folder it cannot write and a switch that will not stay on. Root
 * can put it right on every start, which makes the switch independent of an
 * install script having run. */

#define CONTROL_DIR SANAD_DIR "/control"
#define CONTROL_PLIST SANAD_DIR "/com.abdullah.sanad.control.plist"
#define DAEMON_PLIST SANAD_DIR "/com.abdullah.sanad.daemon.plist"

static NSString *sanad_jbroot(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *roots = @[ @"/private/var/containers/Bundle/Application",
                        @"/var/mobile/Containers/Shared/AppGroup",
                        @"/private/var/mobile/Containers/Shared/AppGroup" ];
    for (NSString *root in roots) {
        for (NSString *name in [fm contentsOfDirectoryAtPath:root error:NULL]) {
            if (![name hasPrefix:@".jbroot-"]) continue;
            NSString *dir = [root stringByAppendingPathComponent:name];
            NSString *bin = [dir stringByAppendingPathComponent:@"usr/libexec/sanad/sanadd"];
            if ([fm isExecutableFileAtPath:bin]) return dir;
        }
    }
    return nil;
}

/* Stable copies, so a restart command never has to carry a jbroot name that
 * changes when the bootstrap app is reinstalled. */
static void copy_plists_for_restart(void) {
    NSString *root = sanad_jbroot();
    if (!root.length) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *name in @[ @"com.abdullah.sanad.daemon.plist",
                              @"com.abdullah.sanad.control.plist" ]) {
        NSString *src = [NSString stringWithFormat:@"%@/basebin/LaunchDaemons/%@", root, name];
        NSString *dst = [NSString stringWithFormat:@"%s/%@", SANAD_DIR, name];
        if (![fm fileExistsAtPath:src]) continue;
        if ([fm fileExistsAtPath:dst]) [fm removeItemAtPath:dst error:NULL];
        if ([fm copyItemAtPath:src toPath:dst error:NULL]) chmod(dst.UTF8String, 0644);
    }
}

static void ensure_control_dir(void) {
    struct passwd *pw = getpwnam("mobile");
    uid_t uid = pw ? pw->pw_uid : 501;
    gid_t gid = pw ? pw->pw_gid : 501;
    mkdir(CONTROL_DIR, 0700);
    chown(CONTROL_DIR, uid, gid);
    chmod(CONTROL_DIR, 0700);
    const char *files[] = { "enabled", "topic-cmd", "topic-res", "seen", "control.log" };
    for (size_t i = 0; i < sizeof files / sizeof *files; i++) {
        char path[512];
        snprintf(path, sizeof path, "%s/%s", CONTROL_DIR, files[i]);
        int fd = open(path, O_CREAT | O_WRONLY, 0600);
        if (fd >= 0) close(fd);
        chown(path, uid, gid);
        chmod(path, 0600);
    }
}

static int run_launchctl(NSArray<NSString *> *args) {
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0);
    char *argv[8];
    int i = 0;
    argv[i++] = (char *)"/bin/launchctl";
    for (NSString *a in args) if (i < 7) argv[i++] = (char *)a.UTF8String;
    argv[i] = NULL;
    pid_t pid = 0;
    int rc = posix_spawn(&pid, "/bin/launchctl", &actions, NULL, argv, NULL);
    posix_spawn_file_actions_destroy(&actions);
    if (rc != 0) return -rc;
    int status = 0;
    for (int k = 0; k < 50; k++) {
        if (waitpid(pid, &status, 0) == pid) break;
        usleep(100000);
    }
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

/* Loads the helper's job now. Root only, and safe to repeat: bootout of a job
 * that is not there just fails and the bootstrap is what matters. */
static BOOL control_reload(void) {
    ensure_control_dir();
    copy_plists_for_restart();
    if (access(CONTROL_PLIST, R_OK) != 0) {
        SLOG(SANAD_LEVEL_WARNING, "control.reload", @"no plist at %s", CONTROL_PLIST);
        return NO;
    }
    run_launchctl(@[ @"bootout", @"system/com.abdullah.sanad.control" ]);
    int rc = run_launchctl(@[ @"bootstrap", @"system", @CONTROL_PLIST ]);
    SLOG(SANAD_LEVEL_INFO, "control.reload", @"bootstrap rc=%d", rc);
    return rc == 0;
}

/* Where this binary actually is, and the jbroot it came from. Both go into
 * boot.json: when a file the deb should have laid down is missing, this is the
 * one fact that says whether the package landed somewhere the app is not
 * looking, instead of guessing. */
static NSString *sanad_exe_path(void) {
    char buf[PATH_MAX];
    uint32_t size = sizeof buf;
    if (_NSGetExecutablePath(buf, &size) != 0) return nil;
    char resolved[PATH_MAX];
    if (!realpath(buf, resolved)) return nil;
    return [NSString stringWithUTF8String:resolved];
}

static void answer_command(NSString *name, NSDictionary *payload) {
    NSString *path = [@OUT_DIR stringByAppendingPathComponent:name];
    NSData *d = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!d) return;
    [d writeToFile:path atomically:YES];
    chmod(path.UTF8String, 0644);
    chown(path.UTF8String, 501, 501);
}

static void handle_command_file(NSString *path, NSString *name) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSDictionary *cmd = nil;
    if (data.length) {
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if ([obj isKindOfClass:[NSDictionary class]]) cmd = obj;
    }
    if (!cmd) {
        answer_command(name, @{ @"ok" : @NO, @"error" : @"not json" });
    } else {
        NSString *c = cmd[@"cmd"] ?: @"";
        if ([c isEqualToString:@"ping"]) {
            answer_command(name, @{ @"ok" : @YES,
                                    @"result" : @{ @"pong" : @YES,
                                                   @"ts" : @([[NSDate date] timeIntervalSince1970]),
                                                   @"session" : [NSString stringWithUTF8String:sanad_log_session()],
                                                   @"pid" : @(getpid()) } });
            SLOG(SANAD_LEVEL_INFO, "inbox.ping", @"ping from the app");
        } else if ([c isEqualToString:@"set_level"]) {
            NSString *want = cmd[@"level"];
            int lvl = sanad_log_parse_level(want.UTF8String);
            sanad_log_set_level(lvl);
            FILE *f = fopen(SANAD_DIR "/log-level", "w");
            if (f) { fprintf(f, "%s\n", sanad_log_level_name(lvl)); fclose(f); }
            answer_command(name, @{ @"ok" : @YES,
                                    @"result" : @{ @"level" : [NSString stringWithUTF8String:sanad_log_level_name(lvl)] } });
            SLOG(SANAD_LEVEL_INFO, "inbox.command", @"set_level %s", sanad_log_level_name(lvl));
        } else if ([c isEqualToString:@"export"]) {
            NSString *bundle = do_export();
            if (bundle) answer_command(name, @{ @"ok" : @YES, @"result" : @{ @"bundle" : bundle } });
            else answer_command(name, @{ @"ok" : @NO, @"error" : @"export failed" });
        } else if ([c isEqualToString:@"handover"]) {
            BOOL ok = do_handover();
            if (ok) answer_command(name, @{ @"ok" : @YES, @"result" : @{ @"cleared" : @YES } });
            else answer_command(name, @{ @"ok" : @NO, @"error" : @"handover not verified" });
        } else if ([c isEqualToString:@"control_reload"]) {
            /* the app cannot register a root daemon itself, so it asks for it */
            BOOL loaded = control_reload();
            answer_command(name, @{ @"ok" : @YES, @"result" : @{ @"loaded" : @(loaded) } });
        } else if ([c isEqualToString:@"open_app"]) {
            NSString *bid = cmd[@"bundle_id"];
            if (![bid isKindOfClass:[NSString class]] || !bid.length) {
                answer_command(name, @{ @"ok" : @NO, @"error" : @"no bundle_id" });
            } else if (!app_allowed(bid)) {
                answer_command(name, @{ @"ok" : @NO, @"error" : @"not-allowed" });
                SLOG(SANAD_LEVEL_WARNING, "inbox.open", @"open_app refused for %s", bid.UTF8String);
            } else if (launch_app(bid)) {
                answer_command(name, @{ @"ok" : @YES, @"result" : @{ @"bundle_id" : bid } });
                SLOG(SANAD_LEVEL_INFO, "inbox.open", @"open_app %s", bid.UTF8String);
            } else {
                answer_command(name, @{ @"ok" : @NO, @"error" : @"launch failed" });
                SLOG(SANAD_LEVEL_ERROR, "inbox.open", @"open_app failed for %s", bid.UTF8String);
            }
        } else {
            answer_command(name, @{ @"ok" : @NO, @"error" : @"unknown" });
            SLOG(SANAD_LEVEL_INFO, "inbox.command", @"unknown command: %s", c.UTF8String ?: "");
        }
    }
    NSString *dest = [@DONE_DIR stringByAppendingPathComponent:name];
    rename(path.UTF8String, dest.UTF8String);
}

static void service_inbox(void) {
    ensure_app_dirs();
    DIR *d = opendir(INBOX_DIR);
    if (!d) return;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (e->d_name[0] == '.') continue;
        if (!strcmp(e->d_name, "done")) continue;
        NSString *name = [NSString stringWithUTF8String:e->d_name];
        NSString *path = [@INBOX_DIR stringByAppendingPathComponent:name];
        handle_command_file(path, name);
    }
    closedir(d);
}

/* Two files anyone can drop with a file manager: ask for a bundle, and confirm
 * the bundle reached its destination. SIGUSR1 and SIGUSR2 do the same thing. */
/* Runs the probe block inside the daemon. This exists because a binary
 * launched from a shell is judged by that shell's signing context: the probe
 * was killed at exec there, while this process is launchd-registered and
 * signed with the platform entitlements. Same checks, same output, no exec. */
static void do_probe(void) {
    char *block = calloc(1, 8192);
    if (!block) {
        SLOG(SANAD_LEVEL_ERROR, "probe.fail", @"no memory for the probe block");
        return;
    }
    double t0 = now_ms();
    sanadprobe_block(block, 8192);
    FILE *f = fopen(PROBE_OUT, "w");
    if (f) {
        fputs(block, f);
        fclose(f);
        /* 0644 on purpose: the app runs as mobile and has to be able to read
         * this without being root */
        chmod(PROBE_OUT, 0644);
        SLOG(SANAD_LEVEL_INFO, "probe.done", @"wrote %s (%.0f ms)", PROBE_OUT, now_ms() - t0);
    } else {
        SLOG(SANAD_LEVEL_ERROR, "probe.fail", @"cannot write %s: %s", PROBE_OUT, strerror(errno));
    }
    free(block);
}

static void service_triggers(void) {
    if (gExport || access(EXPORT_TRIGGER, F_OK) == 0) {
        gExport = 0;
        unlink(EXPORT_TRIGGER);
        do_export();
    }
    if (access(PROBE_TRIGGER, F_OK) == 0) {
        unlink(PROBE_TRIGGER);
        /* on its own queue: the probe can take a few seconds and the relay
         * must not wait behind it */
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ do_probe(); });
    }
    if (gHandover || access(HANDOVER_TRIGGER, F_OK) == 0) {
        gHandover = 0;
        unlink(HANDOVER_TRIGGER);
        do_handover();
    }
    service_inbox();
}

// ---- main ------------------------------------------------------------------

int main(int argc, char **argv) {
    @autoreleasepool {
        [[NSFileManager defaultManager] createDirectoryAtPath:@SANAD_DIR
                                 withIntermediateDirectories:YES attributes:nil error:nil];
        // the app runs as mobile and drops command files here
        mkdir(INBOX_DIR, 0777);
        chmod(INBOX_DIR, 0777);

        NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"embedded-none";
        NSString *device = device_string();
        sanad_log_config cfg;
        memset(&cfg, 0, sizeof cfg);
        cfg.dir = SANAD_DIR;
        cfg.module = "sanadd";
        cfg.version = ver.UTF8String;
        cfg.device = device.UTF8String;
        cfg.min_level = SANAD_LEVEL_INFO;
        cfg.max_bytes = 512 * 1024;
        cfg.keep = 3;
        cfg.console = 1;
        sanad_log_init(&cfg);
        /* boot.start comes before the persisted level is applied, and it is
         * written even when that level would filter it: a log whose own first
         * line is missing cannot be trusted to say why. */
        sanad_log_forced(SANAD_LEVEL_INFO, "boot", "main", "boot.start",
                         "start uid=%d euid=%d version=%s device=%s session=%s",
                         getuid(), geteuid(), cfg.version, cfg.device,
                         sanad_log_session());
        sanad_log_reload_level();

        signal(SIGTERM, on_term);
        signal(SIGINT, on_term);
        signal(SIGHUP, on_term);
        signal(SIGUSR1, on_usr1);
        signal(SIGUSR2, on_usr2);

        load_private_frameworks();
        SLOG(SANAD_LEVEL_INFO, "boot.start",
             @"start uid=%d euid=%d version=%@ device=%@ boot=%.0f session=%@",
             getuid(), geteuid(), ver, device, boot_time(),
             [NSString stringWithUTF8String:sanad_log_session()]);
        write_json(@BOOT_PATH, @{ @"ts": @([[NSDate date] timeIntervalSince1970]),
                                 @"pid": @(getpid()), @"uid": @(geteuid()),
                                 @"boot": @(boot_time()), @"version": ver,
                                 @"device": device,
                                 @"session": [NSString stringWithUTF8String:sanad_log_session()],
                                 @"exe": sanad_exe_path() ?: @"" });

        NSString *exe = sanad_exe_path();
        if (exe.length) {
            NSString *helper = [[exe stringByDeletingLastPathComponent]
                                stringByAppendingPathComponent:@"sanadctl"];
            if (access(helper.UTF8String, X_OK) != 0)
                SLOG(SANAD_LEVEL_WARNING, "control.helper",
                     @"no sanadctl next to %@ — the deb did not lay it down there", exe);
        }
        ensure_control_dir();
        copy_plists_for_restart();
        sanad_relay_start();

        // first look at the frontmost app, so the boot notification can name it
        NSDictionary *first = poll_frontmost();
        NSString *body = first[@"name"]
            ? [NSString stringWithFormat:@"أنا شغال. قدامك دلوقتي: %@", first[@"name"]]
            : @"أنا شغال ومستني أمرك.";
        notify(@"سند", body);

        NSMutableDictionary *last = [first mutableCopy];
        write_json(@STATE_PATH, last);

        while (gRun) {
            @autoreleasepool {
                service_triggers();
                sanad_log_reload_level();
                NSDictionary *now = poll_frontmost();
                if (![now[@"bundleId"] isEqual:last[@"bundleId"]]) {
                    NSDictionary *from = @{ @"bundleId" : last[@"bundleId"] ?: @"",
                                            @"name" : last[@"name"] ?: @"" };
                    NSDictionary *to = @{ @"bundleId" : now[@"bundleId"] ?: @"",
                                          @"name" : now[@"name"] ?: @"" };
                    NSDictionary *io = @{ @"from" : from, @"to" : to,
                                          @"route" : now[@"route"] ?: @"none" };
                    sanad_log_write(SANAD_LEVEL_INFO, "frontmost", "main", "frontmost.change",
                                    json_of(io), json_of(now), 0.0, "%s",
                                    [[NSString stringWithFormat:@"frontmost %@ -> %@ (route=%@)",
                                      last[@"bundleId"] ?: @"-", now[@"bundleId"] ?: @"-",
                                      now[@"route"] ?: @"-"] UTF8String]);
                    last = [now mutableCopy];
                    last[@"ts"] = @([[NSDate date] timeIntervalSince1970]);
                    write_json(@STATE_PATH, last);
                }
                /* The inbox is serviced every 100 ms, not once per two-second
                 * pass: a ping that landed just after a pass, behind a
                 * frontmost poll that itself takes seconds, read on the phone
                 * as a timeout even though the daemon was about to answer. */
                for (int i = 0; i < 20 && gRun; i++) {
                    usleep(100000);
                    service_triggers();
                }
            }
        }
        SLOG(SANAD_LEVEL_INFO, "boot.exit", @"exiting on signal");
        sanad_log_shutdown();
        return 0;
    }
}
