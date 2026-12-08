#import <UIKit/UIKit.h>

/* One daemon file, whole, scrollable and selectable, so a phone with no
 * terminal can still be read: install.log, launchd.err, launch.log, boot.json. */
@interface SanadFileViewController : UIViewController
- (instancetype)initWithPath:(NSString *)path title:(NSString *)title;
@end
