#import <Foundation/Foundation.h>

/* Arabic names for the apps سند talks about, from the app table in
 * docs/steps-1-2-spec.md section 4. The daemon's own localizedName is not used:
 * it follows the phone's language, and these rows are the ones the phrase table
 * already matches. */
@interface SanadNames : NSObject
+ (NSString *)arabicNameForBundle:(NSString *)bundleId;
@end
