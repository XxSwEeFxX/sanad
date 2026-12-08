#import "SanadDaemon.h"
#include <errno.h>
#include <signal.h>
#include <unistd.h>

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

- (BOOL)isAlive {
    _downReason = nil;
    NSDictionary *boot = [self boot];
    if (!boot) { _downReason = @"مفيش boot.json، الديمون عمره ما اشتغل"; return NO; }
    long pid = [boot[@"pid"] longValue];
    if (pid <= 0) { _downReason = @"boot.json من غير pid"; return NO; }
    if (kill((pid_t)pid, 0) != 0 && errno != EPERM) {
        _downReason = [NSString stringWithFormat:@"العملية %ld مش موجودة", pid];
        return NO;
    }
    double stamp = [boot[@"boot"] doubleValue];
    if (stamp > 0) {
        double now = [[NSDate date] timeIntervalSince1970];
        double uptime = [[NSProcessInfo processInfo] systemUptime];
        double currentBoot = now - uptime;
        if (fabs(currentBoot - stamp) > 60.0) {
            _downReason = @"الجهاز اتعمل restart بعد آخر مرة اشتغل فيها";
            return NO;
        }
    }
    return YES;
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

- (NSArray<NSDictionary *> *)recentRecords:(NSUInteger)max {
    return [self recordsMatching:nil max:max];
}

- (void)sendCommand:(NSDictionary *)command completion:(void (^)(NSDictionary *))completion {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *inbox = [self pathFor:@"inbox"];
    if (![fm fileExistsAtPath:inbox]) {
        [fm createDirectoryAtPath:inbox withIntermediateDirectories:YES attributes:nil error:NULL];
    }
    NSString *name = [[[NSUUID UUID] UUIDString] stringByAppendingString:@".json"];
    NSString *path = [inbox stringByAppendingPathComponent:name];
    NSData *body = [NSJSONSerialization dataWithJSONObject:command options:0 error:NULL];
    NSError *err = nil;
    if (!body || ![body writeToFile:path options:NSDataWritingAtomic error:&err]) {
        NSLog(@"sanad: command write failed: %@", err.localizedDescription);
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(@{ @"ok" : @NO, @"error" : @"write failed" }); });
        }
        return;
    }
    NSString *replyPath = [[self pathFor:@"out"] stringByAppendingPathComponent:name];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *reply = nil;
        for (int i = 0; i < 40; i++) {   // up to 2 s
            NSData *d = [NSData dataWithContentsOfFile:replyPath];
            if (d.length) {
                id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
                if ([obj isKindOfClass:[NSDictionary class]]) { reply = obj; break; }
            }
            usleep(50 * 1000);
        }
        if (!completion) return;
        NSDictionary *final = reply ?: @{ @"ok" : @NO, @"error" : @"timeout" };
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

- (void)confirmHandover:(void (^)(NSDictionary *))completion {
    [self sendCommand:@{ @"cmd" : @"handover" } completion:completion];
}

@end
