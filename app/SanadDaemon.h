/* SanadDaemon.h -- the app's only door to the daemon, per
 * docs/sanad-app-daemon-contract.md.
 *
 * Files, not network. The app reads what the daemon writes under
 * /var/mobile/sanad and writes one JSON command per file into inbox/. The
 * daemon answers in out/<same name>.json. Both directories are owned by mobile
 * so no entitlement beyond no-sandbox is needed to talk to it.
 */
#import <Foundation/Foundation.h>

@interface SanadDaemon : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) NSString *directory;

- (NSDictionary *)jsonNamed:(NSString *)name;
- (NSDictionary *)state;
- (NSDictionary *)session;
- (NSDictionary *)boot;

/* pid alive and boot.json belongs to this boot. */
- (BOOL)isAlive;
- (NSString *)downReason;

/* frontmost.change records, oldest first. */
- (NSArray<NSDictionary *> *)history:(NSUInteger)max;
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

@end
