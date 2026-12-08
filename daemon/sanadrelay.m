/* sanadrelay.m -- commands in on one ntfy topic, results out on the other.
 *
 * Everything runs on one serial queue: the session's delegate queue is that
 * queue, the two-second switch check is a dispatch source on it, and reconnects
 * are dispatch_after on it. The daemon's main thread is a busy C loop and never
 * services the main queue, so nothing here may depend on it.
 *
 * Off unless /var/mobile/sanad/control/enabled says 1. Two verbs, one app on
 * the open_app allow-list, results in plaintext.
 */
#import <Foundation/Foundation.h>
#include <unistd.h>
#include <pwd.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/sysctl.h>
#include <mach-o/dyld.h>

#include "sanadlog.h"
#include "sanadrelay.h"

#define SANAD_DIR     "/var/mobile/sanad"
#define CONTROL_DIR   SANAD_DIR "/control"
#define ENABLED_PATH  CONTROL_DIR "/enabled"
#define CMD_TOPIC     CONTROL_DIR "/topic-cmd"
#define RES_TOPIC     CONTROL_DIR "/topic-res"
#define SEEN_PATH     CONTROL_DIR "/seen"
#define CTL_LOG       CONTROL_DIR "/control.log"

static NSString *const kOwnBundle = @"com.abdullah.sanad.app";
static const NSTimeInterval kFreshness = 300.0;   /* five minutes */
static const NSTimeInterval kMaxBackoff = 60.0;

static NSArray<NSString *> *allowList(void) {
    return @[ @"net.whatsapp.WhatsApp", @"com.google.ios.youtube" ];
}

/* A leaked topic should not turn the phone into a toy: thirty accepted commands
 * a minute, then a refusal that is published once. */
static const NSUInteger kMaxPerMinute = 30;

#define RLOG(op, fmt, ...) \
    sanad_log_write(SANAD_LEVEL_INFO, "relay", __func__, op, NULL, NULL, 0.0, fmt, ##__VA_ARGS__)

static NSString *readText(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d.length) return nil;
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSDictionary *readJSON(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d.length) return nil;
    id o = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
    return [o isKindOfClass:[NSDictionary class]] ? o : nil;
}

/* One line for the phone's own console, which runs as mobile: the file has to
 * stay readable by it, so it is written 0644 and handed to mobile each time. */
static void ctlLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *body = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [df stringFromDate:[NSDate date]], body];
    struct passwd *pw = getpwnam("mobile");
    uid_t uid = pw ? pw->pw_uid : 501;
    gid_t gid = pw ? pw->pw_gid : 501;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:@(CTL_LOG) error:NULL];
    if ([attrs[NSFileSize] unsignedLongLongValue] > 64 * 1024) [fm removeItemAtPath:@(CTL_LOG) error:NULL];
    if (![fm fileExistsAtPath:@(CTL_LOG)]) [fm createFileAtPath:@(CTL_LOG) contents:nil attributes:nil];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:@(CTL_LOG)];
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    }
    chown(CTL_LOG, uid, gid);
    chmod(CTL_LOG, 0644);
}

/* The newest frontmost.change whose target is not this app: the same record the
 * app's card shows. */
static NSDictionary *lastFrontNotSelf(void) {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:@(SANAD_DIR "/sanad.jsonl")];
    if (!fh) return nil;
    NSData *tail = nil;
    @try {
        unsigned long long size = [fh seekToEndOfFile];
        const unsigned long long window = 256 * 1024;
        [fh seekToFileOffset:size > window ? size - window : 0];
        tail = [fh readDataToEndOfFile];
    } @catch (NSException *e) {
        tail = nil;
    }
    [fh closeFile];
    NSString *text = tail ? [[NSString alloc] initWithData:tail encoding:NSUTF8StringEncoding] : nil;
    if (!text.length) return nil;
    for (NSString *line in [[text componentsSeparatedByString:@"\n"] reverseObjectEnumerator]) {
        if (line.length < 2) continue;
        NSDictionary *rec = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding]
                                                           options:0 error:NULL];
        if (![rec isKindOfClass:[NSDictionary class]]) continue;
        if (![rec[@"op"] isEqualToString:@"frontmost.change"]) continue;
        NSDictionary *io = rec[@"in"];
        if ([io isKindOfClass:[NSString class]]) {
            io = [NSJSONSerialization JSONObjectWithData:[(NSString *)io dataUsingEncoding:NSUTF8StringEncoding]
                                                 options:0 error:NULL];
        }
        if (![io isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *to = io[@"to"];
        if (![to isKindOfClass:[NSDictionary class]]) continue;
        NSString *bid = to[@"bundleId"];
        if (!bid.length || [bid isEqualToString:kOwnBundle]) continue;
        return @{ @"bundleId" : bid, @"name" : to[@"name"] ?: @"", @"ts" : rec[@"ts"] ?: @"" };
    }
    return nil;
}

static NSDictionary *stateAnswer(void) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    NSDictionary *boot = readJSON(@(SANAD_DIR "/boot.json"));
    NSDictionary *state = readJSON(@(SANAD_DIR "/state.json"));
    out[@"daemon"] = boot ? @{ @"version" : boot[@"version"] ?: @"",
                               @"pid" : boot[@"pid"] ?: @0,
                               @"session" : boot[@"session"] ?: @"" } : (id)[NSNull null];
    NSDictionary *front = lastFrontNotSelf();
    out[@"last_front"] = front ?: (id)[NSNull null];
    out[@"state_now"] = state ? @{ @"bundleId" : state[@"bundleId"] ?: @"",
                                   @"name" : state[@"name"] ?: @"",
                                   @"ts" : state[@"ts"] ?: @0 } : (id)[NSNull null];
    return out;
}

@interface SanadRelay : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSURLSession *streamSession;
@property (nonatomic, strong) NSURLSession *publishSession;
@property (nonatomic, strong) NSURLSessionDataTask *stream;
@property (nonatomic, strong) NSMutableData *buffer;
@property (nonatomic, strong) NSMutableOrderedSet *seen;
@property (nonatomic, copy) NSString *currentTopic;
@property (nonatomic) NSTimeInterval backoff;
@property (nonatomic) BOOL connected;
@property (nonatomic) BOOL running;
@property (nonatomic) BOOL saidWaiting;
@property (nonatomic) dispatch_source_t timer;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *recent;
@end

@implementation SanadRelay

- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.abdullah.sanad.relay", DISPATCH_QUEUE_SERIAL);
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 3600;
        cfg.timeoutIntervalForResource = 0;
        cfg.HTTPAdditionalHeaders = @{ @"User-Agent" : @"sanad-daemon/1" };
        _streamSession = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];
        _publishSession = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]];
        _buffer = [NSMutableData data];
        _seen = [NSMutableOrderedSet orderedSet];
        _recent = [NSMutableArray array];
        _backoff = 1.0;
        [self loadSeen];
    }
    return self;
}

- (void)loadSeen {
    NSString *text = readText(@(SEEN_PATH));
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (line.length > 3) [self.seen addObject:line];
    }
    while (self.seen.count > 200) [self.seen removeObjectAtIndex:0];
}

- (void)rememberSeen:(NSString *)ident {
    if (!ident.length) return;
    [self.seen addObject:ident];
    while (self.seen.count > 200) [self.seen removeObjectAtIndex:0];
    NSString *joined = [[self.seen array] componentsJoinedByString:@"\n"];
    [joined writeToFile:@(SEEN_PATH) atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    struct passwd *pw = getpwnam("mobile");
    chown(SEEN_PATH, pw ? pw->pw_uid : 501, pw ? pw->pw_gid : 501);
    chmod(SEEN_PATH, 0644);
}

- (BOOL)enabled { return [readText(@(ENABLED_PATH)) isEqualToString:@"1"]; }

- (BOOL)rateAllows:(double)now {
    while (self.recent.count && now - self.recent.firstObject.doubleValue > 60.0)
        [self.recent removeObjectAtIndex:0];
    if (self.recent.count >= kMaxPerMinute) return NO;
    [self.recent addObject:@(now)];
    return YES;
}

- (void)startTimer {
    self.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.queue);
    dispatch_source_set_timer(self.timer, dispatch_time(DISPATCH_TIME_NOW, 0),
                              2ull * NSEC_PER_SEC, 500ull * NSEC_PER_MSEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(self.timer, ^{ [weakSelf tick]; });
    dispatch_resume(self.timer);
}

- (void)tick {
    if (![self enabled]) {
        self.saidWaiting = NO;
        if (self.running || self.stream) {
            self.running = NO;
            [self.stream cancel];
            self.stream = nil;
            if (self.connected) {
                self.connected = NO;
                RLOG("relay.off", "switch is 0, stream closed");
                ctlLog(@"channel off: switch is 0");
            } else {
                RLOG("relay.off", "switch is 0");
            }
        }
        return;
    }
    NSString *topic = readText(@(CMD_TOPIC));
    if (!topic.length) {
        if (self.running || self.stream) {
            self.running = NO;
            [self.stream cancel];
            self.stream = nil;
            RLOG("relay.waiting", "switch is 1 but there is no command topic");
        } else if (!self.saidWaiting) {
            self.saidWaiting = YES;
            RLOG("relay.waiting", "switch is 1, no command topic yet");
        }
        return;
    }
    if (self.running && [topic isEqualToString:self.currentTopic]) return;
    [self.stream cancel];
    self.stream = nil;
    self.currentTopic = topic;
    self.running = YES;
    self.backoff = 1.0;
    [self connect];
}

- (void)connect {
    NSString *topic = readText(@(CMD_TOPIC));
    if (!topic.length || ![self enabled]) { self.running = NO; return; }
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://ntfy.sh/%@/json", topic]];
    if (!url) { RLOG("relay.badurl", "could not build the stream url"); return; }
    /* the topic is the capability, so only its length is ever written down */
    RLOG("relay.connect", "connecting, topic length %lu", (unsigned long)topic.length);
    [self.buffer setLength:0];
    self.stream = [self.streamSession dataTaskWithURL:url];
    [self.stream resume];
}

- (NSString *)reasonForError:(NSError *)error {
    if (!error) return @"closed";
    switch (error.code) {
        case NSURLErrorNotConnectedToInternet: return @"no-network";
        case NSURLErrorNetworkConnectionLost: return @"connection-lost";
        case NSURLErrorTimedOut: return @"timeout";
        case NSURLErrorCannotConnectToHost: return @"cannot-connect";
        case NSURLErrorDNSLookupFailed: return @"dns";
        case NSURLErrorCannotFindHost: return @"dns";
        case NSURLErrorSecureConnectionFailed: return @"tls";
        default: return [NSString stringWithFormat:@"code-%ld", (long)error.code];
    }
}

- (void)retryLater {
    if (![self enabled]) return;
    NSTimeInterval wait = self.backoff;
    self.backoff = MIN(self.backoff * 2.0, kMaxBackoff);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), self.queue, ^{
        typeof(self) self2 = weakSelf;
        if (self2 && [self2 enabled] && self2.running) [self2 connect];
    });
}

#pragma mark stream delegate

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    NSInteger code = [(NSHTTPURLResponse *)response statusCode];
    if (code == 200) {
        if (!self.connected) {
            self.connected = YES;
            self.backoff = 1.0;
            RLOG("relay.up", "channel up");
            ctlLog(@"channel up: listening for commands");
        }
    } else {
        RLOG("relay.http", "http %ld", (long)code);
        ctlLog(@"channel: http %ld", (long)code);
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    [self.buffer appendData:data];
    const char *bytes = self.buffer.bytes;
    NSUInteger length = self.buffer.length;
    NSUInteger start = 0;
    for (NSUInteger i = 0; i < length; i++) {
        if (bytes[i] != '\n') continue;
        NSData *lineData = [self.buffer subdataWithRange:NSMakeRange(start, i - start)];
        start = i + 1;
        [self handleLine:lineData];
    }
    if (start > 0) [self.buffer replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
    if (self.buffer.length > 1024 * 1024) [self.buffer setLength:0];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    NSString *reason = [self reasonForError:error];
    BOOL wasConnected = self.connected;
    self.connected = NO;
    self.stream = nil;
    RLOG("relay.down", "channel down: %s", reason.UTF8String);
    ctlLog(@"channel down: %@", reason);
    if (wasConnected || [reason isEqualToString:@"no-network"]) [self retryLater];
    else [self retryLater];
}

#pragma mark commands

- (void)handleLine:(NSData *)lineData {
    if (lineData.length < 2) return;
    id obj = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *envelope = obj;
    if (![envelope[@"event"] isEqualToString:@"message"]) return;
    NSString *body = envelope[@"message"];
    if (body.length == 0) return;
    NSDictionary *cmd = [NSJSONSerialization JSONObjectWithData:[body dataUsingEncoding:NSUTF8StringEncoding]
                                                        options:0 error:NULL];
    if (![cmd isKindOfClass:[NSDictionary class]]) {
        RLOG("relay.drop", "body was not a command object");
        return;
    }
    NSString *ident = cmd[@"id"];
    NSString *verb = cmd[@"verb"];
    double ts = [cmd[@"ts"] doubleValue];
    double now = [[NSDate date] timeIntervalSince1970];
    if (!ident.length || !verb.length) {
        RLOG("relay.drop", "no id or no verb");
        return;
    }
    if (fabs(now - ts) > kFreshness) {
        RLOG("relay.drop", "stale %s by %.0fs", verb.UTF8String, now - ts);
        ctlLog(@"drop %@: stale by %.0fs", verb, now - ts);
        return;
    }
    if ([self.seen containsObject:ident]) {
        RLOG("relay.drop", "repeated id for %s", verb.UTF8String);
        return;
    }
    [self rememberSeen:ident];

    if (![self rateAllows:now]) {
        RLOG("relay.ratelimit", "rate-limited, %lu in the last minute", (unsigned long)self.recent.count);
        ctlLog(@"drop %@: rate-limited", verb);
        [self publish:@{ @"v" : @1, @"id" : ident, @"ts" : @(now), @"verb" : verb,
                         @"ok" : @NO, @"result" : (id)[NSNull null],
                         @"error" : @"rate-limited" }];
        return;
    }

    NSDictionary *result = nil;
    if ([verb isEqualToString:@"state"]) {
        result = @{ @"ok" : @YES, @"result" : stateAnswer() };
    } else if ([verb isEqualToString:@"open_app"]) {
        NSString *bid = cmd[@"args"][@"bundleId"];
        if (![bid isKindOfClass:[NSString class]] || !bid.length) {
            result = @{ @"ok" : @NO, @"error" : @"no-bundle" };
        } else if (![allowList() containsObject:bid]) {
            result = @{ @"ok" : @NO, @"error" : @"not-allowed" };
        } else {
            int launched = sanad_relay_open_app(bid.UTF8String);
            result = launched ? @{ @"ok" : @YES, @"result" : @{ @"bundleId" : bid } }
                              : @{ @"ok" : @NO, @"error" : @"launch failed" };
        }
    } else if ([verb isEqualToString:@"youtube_search"]) {
        NSString *q = cmd[@"args"][@"q"];
        if (![q isKindOfClass:[NSString class]]) {
            result = @{ @"ok" : @NO, @"error" : @"no-query" };
        } else {
            NSString *trimmed = [q stringByTrimmingCharactersInSet:
                                 [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (trimmed.length == 0) {
                result = @{ @"ok" : @NO, @"error" : @"empty-query" };
            } else if ([trimmed dataUsingEncoding:NSUTF8StringEncoding].length > 200) {
                result = @{ @"ok" : @NO, @"error" : @"query-too-long" };
            } else if (sanad_relay_open_youtube_search(trimmed.UTF8String)) {
                result = @{ @"ok" : @YES, @"result" : @{ @"query" : trimmed,
                                                         @"opened" : @"youtube-search" } };
            } else {
                result = @{ @"ok" : @NO, @"error" : @"open failed" };
            }
        }
    } else {
        result = @{ @"ok" : @NO, @"error" : @"unknown-verb" };
    }

    BOOL ok = [result[@"ok"] boolValue];
    NSString *errText = result[@"error"];
    if (![errText isKindOfClass:[NSString class]]) errText = ok ? @"ok" : @"failed";
    RLOG("relay.verb", "%s -> %s", verb.UTF8String, errText.UTF8String);
    ctlLog(@"%@ %@", verb, ok ? @"ok" : (result[@"error"] ?: @"failed"));
    [self publish:@{ @"v" : @1, @"id" : ident, @"ts" : @([[NSDate date] timeIntervalSince1970]),
                     @"verb" : verb, @"ok" : result[@"ok"] ?: @NO,
                     @"result" : result[@"result"] ?: (id)[NSNull null],
                     @"error" : result[@"error"] ?: (id)[NSNull null] }];
}

- (void)publish:(NSDictionary *)payload {
    NSString *topic = readText(@(RES_TOPIC));
    if (!topic.length) {
        RLOG("relay.nopublish", "no result topic, result dropped");
        return;
    }
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!body) return;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[NSString stringWithFormat:@"https://ntfy.sh/%@", topic]]];
    req.HTTPMethod = @"POST";
    req.HTTPBody = body;
    __weak typeof(self) weakSelf = self;
    [[self.publishSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        typeof(self) self2 = weakSelf;
        if (!self2) return;
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        if (err || code >= 300) {
            RLOG("relay.publish", "publish failed: http %ld %s", (long)code,
                 (err.localizedDescription ?: @"no error text").UTF8String);
        } else {
            RLOG("relay.publish", "result published");
        }
    }] resume];
}

@end

static SanadRelay *g_relay = nil;

void sanad_relay_start(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_relay = [SanadRelay new];
        RLOG("relay.start", "relay started, gate is control/enabled");
        [g_relay startTimer];
    });
}
