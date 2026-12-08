#import "SanadAppDelegate.h"
#import "SanadChatViewController.h"
#import "SanadDaemon.h"
#import "SanadDiagnosticsViewController.h"
#import "SanadTheme.h"

@implementation SanadAppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    [UIView appearance].semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;

    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.window.backgroundColor = SANAD_BG;

    SanadChatViewController *chat = [SanadChatViewController new];
    SanadDiagnosticsViewController *diag = [SanadDiagnosticsViewController new];

    UINavigationController *chatNav = [[UINavigationController alloc] initWithRootViewController:chat];
    UINavigationController *diagNav = [[UINavigationController alloc] initWithRootViewController:diag];
    for (UINavigationController *nav in @[ chatNav, diagNav ]) {
        nav.navigationBar.prefersLargeTitles = NO;
        nav.navigationBar.barStyle = UIBarStyleBlack;
        nav.navigationBar.tintColor = SANAD_ACCENT;
        nav.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName : SANAD_TEXT};
        nav.navigationBar.barTintColor = SANAD_BG;
        nav.navigationBar.translucent = NO;
    }
    chat.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"سند" image:[UIImage systemImageNamed:@"bubble.right"] tag:0];
    diag.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"التشخيص" image:[UIImage systemImageNamed:@"waveform.path.ecg"] tag:1];

    UITabBarController *tabs = [UITabBarController new];
    tabs.viewControllers = @[ chatNav, diagNav ];
    tabs.tabBar.barStyle = UIBarStyleBlack;
    tabs.tabBar.tintColor = SANAD_ACCENT;
    tabs.tabBar.unselectedItemTintColor = SANAD_MUTED;

    /* First run makes the two topics, so the console has something to show the
     * first time he opens it rather than a "not made yet" row. The topics are
     * made on the phone and never leave it on their own. */
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        SanadDaemon *d = [SanadDaemon shared];
        if ([d canWriteControl]) {
            [d commandTopic];
            [d resultTopic];
        }
    });

    self.window.rootViewController = tabs;
    [self.window makeKeyAndVisible];
    return YES;
}

@end
