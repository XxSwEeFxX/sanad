/* SanadTheme.h -- the app's colours and metrics in one place.
 *
 * The face follows the approved mockup: dark ground, one card, one typing
 * field, one solid orb. If the mockup's exact values differ, this header is the
 * only file that has to change.
 */
#ifndef SANAD_THEME_H
#define SANAD_THEME_H

#import <UIKit/UIKit.h>

#define SANAD_BG     [UIColor colorWithRed:0.043 green:0.043 blue:0.059 alpha:1.0]
#define SANAD_CARD   [UIColor colorWithRed:0.090 green:0.090 blue:0.110 alpha:1.0]
#define SANAD_FIELD  [UIColor colorWithRed:0.114 green:0.114 blue:0.141 alpha:1.0]
#define SANAD_TEXT   [UIColor whiteColor]
#define SANAD_MUTED  [UIColor colorWithWhite:1.0 alpha:0.55]
#define SANAD_HAIR   [UIColor colorWithWhite:1.0 alpha:0.08]
#define SANAD_ACCENT [UIColor colorWithRed:0.31 green:0.55 blue:0.97 alpha:1.0]
#define SANAD_OK     [UIColor colorWithRed:0.35 green:0.80 blue:0.55 alpha:1.0]
#define SANAD_WARN   [UIColor colorWithRed:0.98 green:0.75 blue:0.30 alpha:1.0]
#define SANAD_ERR    [UIColor colorWithRed:0.95 green:0.35 blue:0.35 alpha:1.0]

#define SANAD_CARD_RADIUS  18.0
#define SANAD_FIELD_HEIGHT 46.0
#define SANAD_ORB          72.0

#endif /* SANAD_THEME_H */
