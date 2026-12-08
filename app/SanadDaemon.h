/* SanadDaemon.h -- the app's only door to the daemon, per
 * docs/sanad-app-daemon-contract.md.
 *
 * Files, not network. The app reads what the daemon writes under
 * /var/mobile/sanad and writes one JSON command per file into inbox/. The
 * daemon answers in out/<same name>.json. Both directories are owned by mobile
 * so no entitlement beyond no-sandbox is needed to talk to it.
 */
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, SanadDaemonStatus) {
    SanadDaemonStatusUp = 0,
    SanadDaemonStatusDown,
    SanadDaemonStatusUnknown,
};

@interface SanadDaemon : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) NSString *directory;

- (NSDictionary *)jsonNamed:(NSString *)name;
- (NSDictionary *)state;
- (NSDictionary *)session;
- (NSDictionary *)boot;

/* Alive on kill(pid, 0) returning 0 or EPERM, gone only on ESRCH, and unknown
 * for any other answer: the contract forbids claiming the daemon is down
 * without ESRCH. downReason carries the why for down and for unknown. */
- (SanadDaemonStatus)status;
- (BOOL)isAlive;
- (NSString *)downReason;

/* YES only when the deb on the phone made inbox/ and mobile can write to it,
 * which is what every write control in the console depends on. */
- (BOOL)canWriteInbox;

/* The device's own boot time, for reading boot.json honestly. */
- (double)deviceBootTime;

/* frontmost.change records, oldest first. */
- (NSArray<NSDictionary *> *)history:(NSUInteger)max;

/* The newest frontmost.change whose target is not this app, as
 * {bundleId, name, ts, route}, or nil when there is none yet. state.json cannot
 * answer this: while the app is open the app itself is frontmost. */
- (NSDictionary *)lastFrontNotSelf;
/* The persisted level the daemon is actually running at, so the console can
 * show it instead of a chip that only looks right. */
- (NSString *)logLevel;

/* the newest records of any kind, oldest first. */
- (NSArray<NSDictionary *> *)recentRecords:(NSUInteger)max;

/* Writes one command and calls back with the daemon's answer (or nil on
 * timeout). The callback always runs on the main thread. */
- (void)sendCommand:(NSDictionary *)command completion:(void (^)(NSDictionary *reply))completion;

/* Shorthand for the commands in the contract. */
- (void)ping:(void (^)(NSDictionary *reply))completion;
- (void)setLevel:(NSString *)level completion:(void (^)(NSDictionary *reply))completion;
- (void)requestExport:(void (^)(NSDictionary *reply))completion;
- (void)confirmHandover:(void (^)(NSDictionary *reply))completion;
/* Asks the root daemon to register the helper's job. The app cannot do that
 * itself, and it is what makes the switch work when a package manager skipped
 * the deb's postinst. */
- (void)controlReload:(void (^)(NSDictionary *reply))completion;

#pragma mark - the remote control helper

/* The helper in the deb runs as mobile and keeps its state in control/. The
 * switch is one file; the two topics are made once, on the phone, and are the
 * only thing a stranger would need to send it a verb. */
- (NSString *)controlDirectory;
/* Where the helper actually is: the stable copy the postinst leaves, or the one
 * inside the jbroot. Empty when the deb on the phone predates it. */
- (NSString *)helperPath;
- (NSString *)controlJobPlistPath;
/* What is really on disk, so the console can say why the switch is locked
 * instead of guessing at a deb version. */
- (NSDictionary *)controlInfo;
/* Makes control/ when the helper is installed but the postinst never got that
 * far. NO when there is no helper to drive. */
- (BOOL)ensureControlDirectory;
- (BOOL)canWriteControl;
- (BOOL)controlEnabled;
- (BOOL)setControlEnabled:(BOOL)on;
- (NSString *)commandTopic;
- (NSString *)resultTopic;

@end
