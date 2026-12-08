/* SanadDiagnosticsViewController.m -- the console from
 * docs/debug-console-spec.md, inside the app.
 *
 * It reads the daemon's own files: session and segment in the header, the last
 * 200 records, level chips that go through the daemon (set_level), export then
 * share then handover, and one tap that copies the bundle for a chat.
 */
#import "SanadDiagnosticsViewController.h"
#import "SanadDaemon.h"
#import "SanadTheme.h"

@interface SanadDiagnosticsViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) UILabel *headerLabel;
@property (nonatomic, strong) UISegmentedControl *levels;
@property (nonatomic, strong) UISwitch *errorsOnly;
@property (nonatomic, strong) NSArray<NSDictionary *> *records;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, copy) NSString *lastBundle;
@end

@implementation SanadDiagnosticsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = SANAD_BG;
    self.view.semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;
    self.title = @"التشخيص";

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    _table.translatesAutoresizingMaskIntoConstraints = NO;
    _table.backgroundColor = SANAD_BG;
    _table.dataSource = self;
    _table.delegate = self;
    [self.view addSubview:_table];
    [NSLayoutConstraint activateConstraints:@[
        [_table.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_table.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    _headerLabel = [UILabel new];
    _headerLabel.numberOfLines = 0;
    _headerLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    _headerLabel.textColor = SANAD_TEXT;

    _levels = [[UISegmentedControl alloc] initWithItems:@[ @"DEBUG", @"INFO", @"WARN", @"ERROR" ]];
    [_levels addTarget:self action:@selector(levelChanged) forControlEvents:UIControlEventValueChanged];

    _errorsOnly = [UISwitch new];
    [_errorsOnly addTarget:self action:@selector(refresh) forControlEvents:UIControlEventValueChanged];

    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:@"تصدير" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(exportTapped)],
        [[UIBarButtonItem alloc] initWithTitle:@"نسخ" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(copyTapped)],
    ];

    [self refresh];
    _timer = [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
}

- (void)dealloc { [_timer invalidate]; }

- (void)refresh {
    SanadDaemon *d = [SanadDaemon shared];
    NSDictionary *session = [d session];
    NSDictionary *boot = [d boot];
    NSString *sid = session[@"session"] ?: @"—";
    NSString *seg = [NSString stringWithFormat:@"%@", session[@"segment"] ?: @"0"];
    NSString *ver = boot[@"version"] ?: @"—";
    BOOL up = [d isAlive];
    self.headerLabel.text = [NSString stringWithFormat:
        @"session: %@\nsegment: %@\nversion: %@\ndaemon:  %@",
        sid, seg, ver, up ? @"up" : [NSString stringWithFormat:@"down — %@", [d downReason] ?: @"?"]];
    self.headerLabel.textColor = up ? SANAD_TEXT : SANAD_WARN;

    NSArray *all = [d recentRecords:200];
    if (self.errorsOnly.isOn) {
        NSMutableArray *errs = [NSMutableArray array];
        for (NSDictionary *r in all) if ([r[@"level"] isEqualToString:@"ERROR"]) [errs addObject:r];
        self.records = errs;
    } else {
        self.records = all;
    }
    [self.table reloadData];
}

- (void)levelChanged {
    NSArray *names = @[ @"DEBUG", @"INFO", @"WARNING", @"ERROR" ];
    NSString *want = names[(NSUInteger)self.levels.selectedSegmentIndex];
    [[SanadDaemon shared] setLevel:want completion:^(NSDictionary *reply) {
        NSLog(@"sanad: set_level %@ -> %@", want, reply);
    }];
}

- (void)exportTapped {
    [[SanadDaemon shared] requestExport:^(NSDictionary *reply) {
        if (![reply[@"ok"] boolValue]) {
            [self say:[NSString stringWithFormat:@"التصدير فشل: %@", reply[@"error"] ?: @"؟"]];
            return;
        }
        self.lastBundle = reply[@"result"][@"bundle"];
        [self shareBundle];
    }];
}

- (void)shareBundle {
    NSString *path = self.lastBundle;
    if (!path.length || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [self say:@"مفيش bundle أشاركه."];
        return;
    }
    NSURL *url = [NSURL fileURLWithPath:path];
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ url ]
                                                                       applicationActivities:nil];
    share.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *err) {
        if (!completed) return;
        [[SanadDaemon shared] confirmHandover:^(NSDictionary *reply) {
            [self say:[reply[@"ok"] boolValue] ? @"تم التسليم، والسجل اتنضف." : @"التسليم مش متأكد، السجل باقي."];
            [self refresh];
        }];
    };
    [self presentViewController:share animated:YES completion:nil];
}

- (void)copyTapped {
    [[SanadDaemon shared] requestExport:^(NSDictionary *reply) {
        NSString *path = reply[@"result"][@"bundle"];
        NSString *text = path.length ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] : nil;
        if (!text.length) { [self say:@"مفيش حاجة أنسخها."]; return; }
        [UIPasteboard generalPasteboard].string = text;
        self.lastBundle = path;
        [self say:@"السجل على الكليبورد، جاهز للزق."];
    }];
}

- (void)say:(NSString *)text {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"سند" message:text
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"تمام" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 1;
    if (section == 1) return 2;
    return (NSInteger)self.records.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 2) return [NSString stringWithFormat:@"آخر %lu سطر", (unsigned long)self.records.count];
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = SANAD_CARD;
    cell.textLabel.numberOfLines = 0;

    if (indexPath.section == 0) {
        [cell.contentView addSubview:self.headerLabel];
        self.headerLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[
            [self.headerLabel.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [self.headerLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [self.headerLabel.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
            [self.headerLabel.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
        ]];
        return cell;
    }
    if (indexPath.section == 1) {
        UIView *view = indexPath.row == 0 ? self.levels : nil;
        if (view) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:view];
            [NSLayoutConstraint activateConstraints:@[
                [view.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                [view.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [view.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            ]];
        } else {
            cell.textLabel.text = @"الأخطاء بس";
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.textLabel.textColor = SANAD_TEXT;
            self.errorsOnly.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:self.errorsOnly];
            [NSLayoutConstraint activateConstraints:@[
                [self.errorsOnly.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [self.errorsOnly.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            ]];
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    NSDictionary *r = self.records[(NSUInteger)indexPath.row];
    NSString *level = r[@"level"] ?: @"?";
    NSString *ts = r[@"ts"] ?: @"";
    if (ts.length > 19) ts = [ts substringFromIndex:11];
    if (ts.length > 8) ts = [ts substringToIndex:8];
    NSString *op = r[@"op"] ?: r[@"fn"] ?: @"";
    NSString *msg = r[@"msg"] ?: @"";
    cell.textLabel.text = [NSString stringWithFormat:@"%@  %-7@  %@\n%@", ts, level, op, msg];
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    cell.textLabel.textColor = SANAD_TEXT;
    if ([level isEqualToString:@"ERROR"]) cell.textLabel.textColor = SANAD_ERR;
    else if ([level isEqualToString:@"WARNING"]) cell.textLabel.textColor = SANAD_WARN;
    else if ([level isEqualToString:@"DEBUG"]) cell.textLabel.textColor = SANAD_MUTED;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != 2) return;
    NSDictionary *r = self.records[(NSUInteger)indexPath.row];
    NSData *d = [NSJSONSerialization dataWithJSONObject:r
                                                options:NSJSONWritingPrettyPrinted error:NULL];
    NSString *text = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    [self say:text ?: @"?"];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

@end
