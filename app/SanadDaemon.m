#import "SanadDaemon.h"
#include <errno.h>
#include <stdlib.h>
#include <signal.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

/* The device's real boot time. NSProcessInfo.systemUptime stops counting while
 * the phone sleeps, so now - uptime drifts later the longer it has been asleep
 * and is not a boot time at all. That drift is what made a daemon that had been
 * running for a minute look like it belonged to an earlier boot. */
static double sanad_device_boot_time(void) {
    struct timeval tv;
    size_t len = sizeof tv;
    int mib[2] = { CTL_KERN, KERN_BOOTTIME };
    memset(&tv, 0, sizeof tv);
    if (sysctl(mib, 2, &tv, &len, NULL, 0) != 0) return 0;
    return (double)tv.tv_sec + (double)tv.tv_usec / 1000000.0;
}

/* The name launchd knows the pid by, so a pid the daemon used to hold cannot
 * pass for a live daemon once a restart reuses it. */
static NSString *sanad_process_name(pid_t pid) {
    struct kinfo_proc info;
    size_t len = sizeof info;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    memset(&info, 0, sizeof info);
    if (sysctl(mib, 4, &info, &len, NULL, 0) != 0) return nil;
    if (info.kp_proc.p_pid != pid) return nil;
    char comm[MAXCOMLEN + 1];
    memcpy(comm, info.kp_proc.p_comm, MAXCOMLEN);
    comm[MAXCOMLEN] = 0;
    if (!comm[0]) return nil;
    return [NSString stringWithUTF8String:comm];
}

@interface SanadDaemon ()
@property (nonatomic, copy) NSString *downReason;
@end

@implementation SanadDaemon

+ (instancetype)shared {
    static SanadDaemon *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[SanadDaemon alloc] init]; });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) _directory = @"/var/mobile/sanad";
    return self;
}

- (NSString *)pathFor:(NSString *)name {
    return [self.directory stringByAppendingPathComponent:name];
}

- (NSDictionary *)jsonNamed:(NSString *)name {
    NSData *d = [NSData dataWithContentsOfFile:[self pathFor:name]];
    if (!d || d.length == 0) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
    return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}

- (NSDictionary *)state { return [self jsonNamed:@"state.json"]; }
- (NSDictionary *)session { return [self jsonNamed:@"session.json"]; }
- (NSDictionary *)boot { return [self jsonNamed:@"boot.json"]; }

- (SanadDaemonStatus)status {
    _downReason = nil;
    NSDictionary *boot = [self boot];
    if (!boot) {
        _downReason = @"مفيش boot.json، يعني الدايمون عمره ما اشتغل على الجهاز";
        return SanadDaemonStatusDown;
    }
    pid_t pid = (pid_t)[boot[@"pid"] longValue];
    if (pid <= 0) { _downReason = @"boot.json من غير pid"; return SanadDaemonStatusDown; }

    /* Alive on 0 or EPERM, which POSIX defines as the process existing and not
     * being ours, exactly the case for mobile asking about a root daemon. Only
     * ESRCH says gone; any other answer means the app does not know. */
    errno = 0;
    int rc = kill(pid, 0);
    int err = errno;
    if (rc != 0 && err == ESRCH) {
        _downReason = [NSString stringWithFormat:@"العملية %d مش موجودة", pid];
        return SanadDaemonStatusDown;
    }
    if (rc != 0 && err != EPERM) {
        _downReason = [NSString stringWithFormat:@"kill رجّع %d، مش عارف أقول", err];
        return SanadDaemonStatusUnknown;
    }

    /* The pid answers; make sure it is still the daemon and not one a restart
     * handed to someone else. A mismatch is not proof of death, so: unknown. */
    NSString *comm = sanad_process_name(pid);
    if (comm.length && ![comm hasPrefix:@"sanadd"]) {
        _downReason = [NSString stringWithFormat:@"الـ pid %d بقى لعملية تانية (%@)", pid, comm];
        return SanadDaemonStatusUnknown;
    }
    return SanadDaemonStatusUp;
}

- (BOOL)isAlive { return [self status] == SanadDaemonStatusUp; }

- (BOOL)canWriteInbox {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *inbox = [self pathFor:@"inbox"];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:inbox isDirectory:&isDir] || !isDir) return NO;
    return [fm isWritableFileAtPath:inbox];
}

#pragma mark - the remote control helper

- (NSString *)controlDirectory {
    return [self.directory stringByAppendingPathComponent:@"control"];
}

/* YES only when the 0.2.2 deb made control/ and mobile can write to it. Every
 * control in the remote section hangs off this. */
static NSArray<NSString *> *sanad_jbroot_globs(void) {
    return @[ @"/private/var/containers/Bundle/Application/.jbroot-*",
              @"/var/mobile/Containers/Shared/AppGroup/.jbroot-*",
              @"/private/var/mobile/Containers/Shared/AppGroup/.jbroot-*" ];
}

- (NSString *)helperPath {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *stable = [self.directory stringByAppendingPathComponent:@"sanadctl"];
    if ([fm isExecutableFileAtPath:stable]) return stable;
    for (NSString *glob in sanad_jbroot_globs()) {
        NSArray *dirs = [fm contentsOfDirectoryAtPath:[glob stringByDeletingLastPathComponent] error:NULL];
        for (NSString *name in dirs) {
            if (![name hasPrefix:@".jbroot-"]) continue;
            NSString *candidate = [[[glob stringByDeletingLastPathComponent]
                                    stringByAppendingPathComponent:name]
                                   stringByAppendingPathComponent:@"usr/libexec/sanad/sanadctl"];
            if ([fm isExecutableFileAtPath:candidate]) return candidate;
        }
    }
    /* The daemon records where it runs from. That is the one place a helper
     * shipped in the same deb is certain to sit, whatever the jbroot is called
     * and whether or not the app is allowed to list its container. */
    NSString *exe = [self boot][@"exe"];
    if ([exe isKindOfClass:[NSString class]] && exe.length) {
        NSString *candidate = [[exe stringByDeletingLastPathComponent]
                               stringByAppendingPathComponent:@"sanadctl"];
        if ([fm isExecutableFileAtPath:candidate]) return candidate;
    }
    return nil;
}

- (NSString *)controlJobPlistPath {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *stable = [self.directory stringByAppendingPathComponent:@"com.abdullah.sanad.control.plist"];
    if ([fm fileExistsAtPath:stable]) return stable;
    NSString *helper = [self helperPath];
    if ([helper hasSuffix:@"/usr/libexec/sanad/sanadctl"]) {
        NSString *root = [helper stringByDeletingLastPathComponent];      /* .../usr/libexec/sanad */
        root = [[root stringByDeletingLastPathComponent] stringByDeletingLastPathComponent]; /* jbroot */
        NSString *plist = [root stringByAppendingPathComponent:@"basebin/LaunchDaemons/com.abdullah.sanad.control.plist"];
        if ([fm fileExistsAtPath:plist]) return plist;
    }
    return nil;
}

- (NSDictionary *)controlInfo {
    NSString *dir = [self controlDirectory];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    BOOL exists = [fm fileExistsAtPath:dir isDirectory:&isDir] && isDir;
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[@"dir"] = dir;
    info[@"dirExists"] = @(exists);
    info[@"writable"] = @(exists && [fm isWritableFileAtPath:dir]);
    info[@"helper"] = [self helperPath] ?: @"";
    info[@"jobPlist"] = [self controlJobPlistPath] ?: @"";
    NSString *log = [dir stringByAppendingPathComponent:@"control.log"];
    NSDictionary *attrs = [fm attributesOfItemAtPath:log error:NULL];
    if (attrs) {
        info[@"logDate"] = attrs[NSFileModificationDate];
        NSString *text = [NSString stringWithContentsOfFile:log encoding:NSUTF8StringEncoding error:NULL];
        NSArray *lines = [text componentsSeparatedByString:@"\n"];
        for (NSInteger i = (NSInteger)lines.count - 1; i >= 0; i--) {
            NSString *line = [lines[(NSUInteger)i] stringByTrimmingCharactersInSet:
                              [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (line.length) { info[@"logLine"] = line; break; }
        }
    }
    return info;
}

- (BOOL)ensureControlDirectory {
    if ([self canWriteControl]) return YES;
    /* No helper on disk means an older deb, and a switch that would drive
     * nothing: say so rather than making a folder that leads nowhere. */
    if (![self helperPath]) return NO;
    [[NSFileManager defaultManager] createDirectoryAtPath:[self controlDirectory]
                             withIntermediateDirectories:YES
                                              attributes:@{ NSFilePosixPermissions : @(0700) }
                                                   error:NULL];
    return [self canWriteControl];
}

- (BOOL)canWriteControl {
    NSString *path = [self controlDirectory];
    BOOL isDir = NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path isDirectory:&isDir] || !isDir) return NO;
    return [fm isWritableFileAtPath:path];
}

- (BOOL)controlEnabled {
    NSString *text = [NSString stringWithContentsOfFile:
                      [[self controlDirectory] stringByAppendingPathComponent:@"enabled"]
                                               encoding:NSUTF8StringEncoding error:NULL];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [text isEqualToString:@"1"];
}

- (BOOL)setControlEnabled:(BOOL)on {
    if (![self canWriteControl]) return NO;
    NSString *path = [[self controlDirectory] stringByAppendingPathComponent:@"enabled"];
    NSError *err = nil;
    NSString *text = on ? @"1\n" : @"0\n";
    if (![text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
        NSLog(@"sanad: could not write the control switch: %@", err);
        return NO;
    }
    [[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions : @(0600) }
                                     ofItemAtPath:path error:NULL];
    return YES;
}

/* 32 characters from a cryptographic source. The topic name is the capability,
 * so this is the only thing standing in front of the two verbs and it must not
 * be guessable or reused. */
static NSString *sanad_random_topic(void) {
    static const char *alphabet = "abcdefghijklmnopqrstuvwxyz0123456789";
    unsigned char buf[32];
    arc4random_buf(buf, sizeof buf);
    NSMutableString *s = [NSMutableString stringWithCapacity:sizeof buf];
    for (size_t i = 0; i < sizeof buf; i++) [s appendFormat:@"%c", alphabet[buf[i] % 36]];
    return s;
}

- (NSString *)controlTopicNamed:(NSString *)name {
    NSString *path = [[self controlDirectory] stringByAppendingPathComponent:name];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length >= 16) return text;
    if (![self canWriteControl]) return nil;
    NSString *made = sanad_random_topic();
    NSError *err = nil;
    if (![[made stringByAppendingString:@"\n"] writeToFile:path atomically:YES
                                                 encoding:NSUTF8StringEncoding error:&err]) {
        NSLog(@"sanad: could not write %@: %@", name, err);
        return nil;
    }
    [[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions : @(0600) }
                                     ofItemAtPath:path error:NULL];
    return made;
}

- (NSString *)commandTopic { return [self controlTopicNamed:@"topic-cmd"]; }
- (NSString *)resultTopic  { return [self controlTopicNamed:@"topic-res"]; }

- (double)deviceBootTime { return sanad_device_boot_time(); }

- (NSString *)logLevel {
    NSData *d = [NSData dataWithContentsOfFile:[self pathFor:@"log-level"]];
    if (!d.length) return nil;
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return s.length ? s : nil;
}

- (NSArray<NSDictionary *> *)recordsMatching:(BOOL (^)(NSDictionary *))match max:(NSUInteger)max {
    NSString *path = [self pathFor:@"sanad.jsonl"];
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return @[];
    NSMutableArray *out = [NSMutableArray array];
    @try {
        unsigned long long size = [fh seekToEndOfFile];
        const unsigned long long window = 512 * 1024;
        [fh seekToFileOffset:size > window ? size - window : 0];
        NSData *data = [fh readDataToEndOfFile];
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!text) return @[];
        for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
            if (line.length < 2) continue;
            id obj = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding]
                                                     options:0 error:NULL];
            if (![obj isKindOfClass:[NSDictionary class]]) continue;
            if (match && !match(obj)) continue;
            [out addObject:obj];
        }
    } @catch (NSException *e) {
        return out;
    } @finally {
        [fh closeFile];
    }
    if (out.count > max) return [out subarrayWithRange:NSMakeRange(out.count - max, max)];
    return out;
}

- (NSArray<NSDictionary *> *)history:(NSUInteger)max {
    return [self recordsMatching:^BOOL(NSDictionary *r) {
        return [r[@"op"] isEqualToString:@"frontmost.change"];
    } max:max];
}

- (NSDictionary *)lastFrontNotSelf {
    static NSString *const ownBundle = @"com.abdullah.sanad.app";
    NSArray<NSDictionary *> *history = [self history:200];
    for (NSInteger i = (NSInteger)history.count - 1; i >= 0; i--) {
        NSDictionary *rec = history[(NSUInteger)i];
        NSDictionary *io = rec[@"in"];
        if ([io isKindOfClass:[NSString class]]) {
            NSData *raw = [(NSString *)io dataUsingEncoding:NSUTF8StringEncoding];
            io = raw ? [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL] : nil;
        }
        if (![io isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *to = io[@"to"];
        if (![to isKindOfClass:[NSDictionary class]]) continue;
        NSString *bid = to[@"bundleId"];
        if (!bid.length || [bid isEqualToString:ownBundle]) continue;
        return @{ @"bundleId" : bid,
                  @"name" : to[@"name"] ?: @"",
                  @"ts" : rec[@"ts"] ?: @"",
                  @"route" : io[@"route"] ?: @"" };
    }
    return nil;
}

- (NSArray<NSDictionary *> *)recentRecords:(NSUInteger)max {
    return [self recordsMatching:nil max:max];
}

- (void)sendCommand:(NSDictionary *)command completion:(void (^)(NSDictionary *))completion {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *inbox = [self pathFor:@"inbox"];
    BOOL hadInbox = [fm fileExistsAtPath:inbox];
    if (!hadInbox) {
        [fm createDirectoryAtPath:inbox withIntermediateDirectories:YES attributes:nil error:NULL];
    }
    NSString *name = [[[NSUUID UUID] UUIDString] stringByAppendingString:@".json"];
    NSString *path = [inbox stringByAppendingPathComponent:name];
    NSData *body = [NSJSONSerialization dataWithJSONObject:command options:0 error:NULL];
    NSError *err = nil;
    if (!body || ![body writeToFile:path options:NSDataWritingAtomic error:&err]) {
        NSLog(@"sanad: command write failed: %@", err.localizedDescription);
        /* The deb's postinst makes the inbox. Missing or refused means the deb
         * on the phone is older than this app, which is a different problem
         * from a daemon that is down, so the app can say which one it is. */
        NSString *code = hadInbox ? @"inbox-refused" : @"no-inbox";
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(@{ @"ok" : @NO, @"error" : code }); });
        }
        return;
    }
    NSString *replyPath = [[self pathFor:@"out"] stringByAppendingPathComponent:name];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *reply = nil;
        /* 12 s: the daemon polls the frontmost app between inbox passes, and a
         * poll can take seconds, so a reply at 2 s is normal, not a failure. */
        for (int i = 0; i < 240; i++) {
            NSData *d = [NSData dataWithContentsOfFile:replyPath];
            if (d.length) {
                id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
                if ([obj isKindOfClass:[NSDictionary class]]) { reply = obj; break; }
            }
            usleep(50 * 1000);
        }
        if (!completion) return;
        NSDictionary *final = reply ?: @{ @"ok" : @NO, @"error" : @"no-reply" };
        dispatch_async(dispatch_get_main_queue(), ^{ completion(final); });
    });
}

- (void)ping:(void (^)(NSDictionary *))completion {
    [self sendCommand:@{ @"cmd" : @"ping" } completion:completion];
}

- (void)setLevel:(NSString *)level completion:(void (^)(NSDictionary *))completion {
    [self sendCommand:@{ @"cmd" : @"set_level", @"level" : level ?: @"INFO" } completion:completion];
}

- (void)requestExport:(void (^)(NSDictionary *))completion {
    [self sendCommand:@{ @"cmd" : @"export" } completion:completion];
}

- (void)controlReload:(void (^)(NSDictionary *))completion {
    [self sendCommand:@{ @"cmd" : @"control_reload" } completion:completion];
}

- (void)confirmHandover:(void (^)(NSDictionary *))completion {
    [self sendCommand:@{ @"cmd" : @"handover" } completion:completion];
}

@end
