/* SanadDiagnosticsViewController.m -- the console from
 * docs/debug-console-spec.md, inside the app.
 *
 * It reads the daemon's own files: session and segment in the header, the files
 * a dead daemon leaves behind (install.log, launchd.err, launch.log, boot.json),
 * the last 200 records, level chips that go through the daemon (set_level),
 * export then share then handover, and one tap that copies the bundle for a chat.
 */
#import "SanadDiagnosticsViewController.h"
#import "SanadDaemon.h"
#import "SanadFileViewController.h"
#import "SanadTheme.h"

/* The daemon version this app was built against; a different one in boot.json
 * means the deb on the phone is not the one that pairs with this build. */
static NSString *const kExpectedDaemonVersion = @"0.2.6";

/* One line a root shell can take as-is. The plist is the stable copy the
 * postinst leaves behind, so it does not care what the jbroot name is now. */
static NSString *const kRestartCommand =
    @"launchctl bootout system/com.abdullah.sanad.daemon; "
    @"launchctl bootstrap system /var/mobile/sanad/com.abdullah.sanad.daemon.plist";

static NSArray *DaemonFiles(void) {
    return @[ @"boot.json", @"install.log", @"launchd.err", @"launch.log",
              @"last-error.json", @"session.json", @"log-level" ];
}

@interface SanadDiagnosticsViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) UILabel *headerLabel;
@property (nonatomic, strong) UISegmentedControl *levels;
@property (nonatomic, strong) UISwitch *errorsOnly;
@property (nonatomic, strong) NSArray<NSDictionary *> *records;
@property (nonatomic, strong) NSArray<NSDictionary *> *files;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, copy) NSString *lastBundle;
@property (nonatomic) SanadDaemonStatus status;
@property (nonatomic) BOOL canWrite;
@property (nonatomic, strong) UISwitch *remote;
@property (nonatomic) BOOL canControl;
@property (nonatomic, copy) NSDictionary *control;
@property (nonatomic) BOOL controlMadeHere;
@property (nonatomic, copy) NSString *cmdTopic;
@property (nonatomic, copy) NSString *resTopic;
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

    _remote = [UISwitch new];
    [_remote addTarget:self action:@selector(remoteChanged) forControlEvents:UIControlEventValueChanged];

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

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refresh];
}

- (void)refresh {
    SanadDaemon *d = [SanadDaemon shared];
    NSDictionary *session = [d session];
    NSDictionary *boot = [d boot];
    NSString *sid = session[@"session"] ?: @"—";
    NSString *seg = [NSString stringWithFormat:@"%@", session[@"segment"] ?: @"0"];
    NSString *ver = boot[@"version"] ?: @"—";
    NSString *pid = boot[@"pid"] ? [NSString stringWithFormat:@"%@", boot[@"pid"]] : @"—";
    self.status = [d status];
    self.canWrite = [d canWriteInbox];

    /* the chip follows the file the daemon actually reads, so the console can
     * never show DEBUG while the daemon runs at ERROR */
    NSArray *levelNames = @[ @"DEBUG", @"INFO", @"WARNING", @"ERROR" ];
    NSString *level = [d logLevel] ?: @"INFO";
    NSUInteger levelIndex = [levelNames indexOfObject:level];
    if (levelIndex != NSNotFound) self.levels.selectedSegmentIndex = (NSInteger)levelIndex;

    NSMutableString *head = [NSMutableString string];
    [head appendFormat:@"session: %@\nsegment: %@\ndaemon:  %@\napp:     %@ (b%@)\nboot:    pid %@",
     sid, seg, ver,
     [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?",
     [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?",
     pid];
    double stamp = [boot[@"boot"] doubleValue];
    /* boot.json has two stamps: ts is when the daemon started, boot is when the
     * device booted. The age line is about the daemon, so it reads ts. */
    double started = [boot[@"ts"] doubleValue];
    if (started > 0) {
        double ago = [[NSDate date] timeIntervalSince1970] - started;
        [head appendFormat:@"، اشتغل قبل %@", [self human:ago]];
    }
    if (self.status == SanadDaemonStatusUp) {
        [head appendString:@"\nstate:   up"];
    } else if (self.status == SanadDaemonStatusUnknown) {
        [head appendFormat:@"\nstate:   مش متأكد — %@", [d downReason] ?: @"؟"];
    } else {
        [head appendFormat:@"\nstate:   down — %@", [d downReason] ?: @"؟"];
    }
    double deviceBoot = [d deviceBootTime];
    if (stamp > 0 && deviceBoot > 0 && fabs(deviceBoot - stamp) > 300.0) {
        [head appendString:@"\n⚠️ boot.json من تشغيل قديم للجهاز"];
    }
    if (boot && ![ver hasPrefix:kExpectedDaemonVersion]) {
        [head appendFormat:@"\n⚠️ الدايمون على الجهاز %@ مش %@", ver, kExpectedDaemonVersion];
    }
    self.headerLabel.text = head;
    self.headerLabel.textColor = self.status == SanadDaemonStatusUp ? SANAD_TEXT : SANAD_WARN;

    /* What is on disk decides this, not a version string. The helper being
     * installed but control/ missing means the postinst never finished, so the
     * app makes the folder itself and says that it did. No helper at all means
     * the deb is older than the switch and the switch stays locked. */
    NSDictionary *before = [d controlInfo];
    self.canControl = [d ensureControlDirectory];
    self.control = [d controlInfo];
    self.controlMadeHere = self.canControl && ![before[@"dirExists"] boolValue];
    self.cmdTopic = self.canControl ? [d commandTopic] : nil;
    self.resTopic = self.canControl ? [d resultTopic] : nil;
    self.remote.on = self.canControl ? [d controlEnabled] : NO;
    self.remote.enabled = self.canControl;

    /* every write control depends on the inbox the 0.2.1 deb makes */
    self.levels.enabled = self.canWrite;
    for (UIBarButtonItem *item in self.navigationItem.rightBarButtonItems) item.enabled = self.canWrite;

    NSMutableArray *files = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *name in DaemonFiles()) {
        NSString *path = [d.directory stringByAppendingPathComponent:name];
        NSError *fErr = nil;
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:&fErr];
        NSMutableDictionary *row = [NSMutableDictionary dictionary];
        row[@"name"] = name;
        row[@"path"] = path;
        if (!attrs && fErr && fErr.code == NSFileReadNoPermissionError) {
            /* the file is there and root owns it: saying "missing" would send
             * him looking for the wrong problem */
            row[@"denied"] = @YES;
        }
        if (attrs) {
            row[@"size"] = attrs[NSFileSize];
            row[@"date"] = attrs[NSFileModificationDate];
            NSString *preview = [self previewOf:path];
            if (preview.length) row[@"preview"] = preview;
        }
        [files addObject:row];
    }
    self.files = files;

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

- (NSString *)human:(double)seconds {
    if (seconds < 90) return [NSString stringWithFormat:@"%.0f ثانية", seconds];
    if (seconds < 5400) return [NSString stringWithFormat:@"%.0f دقيقة", seconds / 60];
    if (seconds < 172800) return [NSString stringWithFormat:@"%.0f ساعة", seconds / 3600];
    return [NSString stringWithFormat:@"%.0f يوم", seconds / 86400];
}

/* The newest non-empty line, which for install.log is the postinst's last word
 * and for launchd.err is the last thing the daemon said before it died. */
- (NSString *)previewOf:(NSString *)path {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return nil;
    NSString *text = nil;
    @try {
        unsigned long long size = [fh seekToEndOfFile];
        const unsigned long long window = 8 * 1024;
        [fh seekToFileOffset:size > window ? size - window : 0];
        NSData *data = [fh readDataToEndOfFile];
        text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    } @catch (NSException *e) {
        text = nil;
    }
    [fh closeFile];
    if (!text.length) return nil;
    NSArray *lines = [text componentsSeparatedByString:@"\n"];
    for (NSInteger i = (NSInteger)lines.count - 1; i >= 0; i--) {
        NSString *line = [lines[(NSUInteger)i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length) {
            if (line.length > 120) line = [[line substringToIndex:120] stringByAppendingString:@"…"];
            return line;
        }
    }
    return nil;
}

- (void)levelChanged {
    NSArray *names = @[ @"DEBUG", @"INFO", @"WARNING", @"ERROR" ];
    NSString *want = names[(NSUInteger)self.levels.selectedSegmentIndex];
    [[SanadDaemon shared] setLevel:want completion:^(NSDictionary *reply) {
        NSLog(@"sanad: set_level %@ -> %@", want, reply);
    }];
}

- (void)remoteChanged {
    BOOL want = self.remote.isOn;
    BOOL ok = [[SanadDaemon shared] setControlEnabled:want];
    if (!ok) {
        self.remote.on = !want;
        [self say:@"مقدرتش أكتب المفتاح. جرّب تاني، ولو فضل كده ابعتلي سجل التشخيص."];
        return;
    }
    [self refresh];
    /* No second job any more: the daemon itself holds the stream and re-reads
     * this file every two seconds. */
    [self say:want ? @"التحكم شغال. الدايمون نفسه بقى سامع على موضوع الأوامر، وأول سطر هيبان في سجل التحكم تحت."
                   : @"التحكم مقفول. الدايمون بيسيب الموضوع في خلال ثانيتين."];
}

/* One line, no paths, nothing to get wrong: kickstart restarts the job in
 * place, so the new binary runs and the daemon sets the control folder up. */
- (NSString *)daemonRestartCommand {
    return @"launchctl kickstart -k system/com.abdullah.sanad.daemon";
}

- (void)copyTopic:(NSString *)topic label:(NSString *)label {
    if (!topic.length) { [self say:@"الموضوع لسه ماتولدش."]; return; }
    [UIPasteboard generalPasteboard].string = topic;
    [self say:[NSString stringWithFormat:@"%@ على الكليبورد.", label]];
}

- (void)copyRestartCommand {
    [UIPasteboard generalPasteboard].string = kRestartCommand;
    [self say:@"الأمر على الكليبورد. الزقه في تيرمنال كـ root بعد ما تفتح الجيلبريك."];
}

- (void)exportTapped {
    [[SanadDaemon shared] requestExport:^(NSDictionary *reply) {
        id result = [reply isKindOfClass:[NSDictionary class]] ? reply[@"result"] : nil;
        NSString *bundle = [result isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)result)[@"bundle"] : nil;
        if (![reply[@"ok"] boolValue] || ![bundle isKindOfClass:[NSString class]] || !bundle.length) {
            [self say:[NSString stringWithFormat:@"التصدير فشل: %@", reply[@"error"] ?: @"مفيش رد من الدايمون"]];
            return;
        }
        self.lastBundle = bundle;
        [self shareBundle];
    }];
}

- (void)shareBundle {
    NSString *path = self.lastBundle;
    if (!path.length || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [self say:@"مفيش bundle أشاركه."];
        return;
    }
    /* presenting a sheet on top of something already presented is the crash,
     * not the export */
    if (self.presentedViewController) {
        [self say:@"في حاجة مفتوحة على الشاشة، اقفلها وجرّب تاني."];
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
        id result = [reply isKindOfClass:[NSDictionary class]] ? reply[@"result"] : nil;
        NSString *path = [result isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)result)[@"bundle"] : nil;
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

#pragma mark - table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 5; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 1;
    if (section == 1) return 5;
    if (section == 2) return self.status == SanadDaemonStatusUp ? 2 : 3;
    if (section == 3) return (NSInteger)self.files.count;
    return (NSInteger)self.records.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 1) return @"التحكم عن بعد";
    if (section == 3) return @"ملفات الدايمون — دوس على أي ملف";
    if (section == 4) return [NSString stringWithFormat:@"آخر %lu سطر", (unsigned long)self.records.count];
    return nil;
}

/* A disabled control with a reason, not a tap that does nothing. */
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) {
        NSMutableArray *parts = [NSMutableArray array];
        if (!self.canControl) {
            NSString *exe = [[SanadDaemon shared] boot][@"exe"];
            if ([exe isKindOfClass:[NSString class]] && exe.length) {
                [parts addObject:[NSString stringWithFormat:@"مفيش sanadctl جنب الدايمون. الدايمون شغال من %@، والمفروض المساعد يبقى جنبه. ده معناه إن الـ deb اللي اتحمّل مامشاش لآخره أو إن الملف اتشال. نزّل 0.2.4 وأعد تشغيل الدايمون.", exe]];
            } else {
                [parts addObject:@"مفيش مساعد تحكم على الجهاز، والـ deb اللي متثبت أقدم من النسخة اللي فيها المساعد. نزّل 0.2.4 الأول."];
            }
            return [parts componentsJoinedByString:@"\n\n"];
        }
        if (![self.control[@"dirExists"] boolValue] || ![self.control[@"writable"] boolValue]) {
            [parts addObject:@"مجلد control مش جاهز. الدايمون بيعمله ويظبط ملكيته بنفسه أول ما يشتغل، فحدّث الـ deb وأعد تشغيل الدايمون بالأمر اللي تحت."];
        }
        NSDate *date = self.control[@"logDate"];
        NSString *line = self.control[@"logLine"];
        if (date && line.length) {
            [parts addObject:[NSString stringWithFormat:@"آخر سطر في سجل المساعد، قبل %@: %@",
                              [self human:[[NSDate date] timeIntervalSinceDate:date]], line]];
        } else {
            [parts addObject:@"سجل المساعد لسه فاضي: ما اتصلش ولا مرة. إما المفتاح مقفول، أو الوظيفة نفسها مش شغالة."];
        }
        [parts addObject:@"اللي يعرف الموضوعين يقدر يعمل تلاتة حاجات: يسأل عن الحالة، يفتح واتساب أو يوتيوب، ويبعث بحث على يوتيوب يتفتح على النتايج. مش أكتر من كده، ومفيش كتابة ولا دوس على الشاشة."];
        [parts addObject:@"النتايج بترجع على الموضوع التاني زي ما هي، من غير تشفير."];
        return [parts componentsJoinedByString:@"\n\n"];
    }
    if (section == 2 && !self.canWrite) {
        return @"الأوامر مقفولة: مفيش inbox على الجهاز، يعني الـ deb اللي متثبت 0.2.0. نزّل 0.2.1 عشان مستوى السجل والتصدير والتسليم يشتغلوا.";
    }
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
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            cell.textLabel.text = self.remote.on ? @"التحكم عن بعد شغال" : @"التحكم عن بعد مقفول";
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.textLabel.textColor = SANAD_TEXT;
            self.remote.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:self.remote];
            [NSLayoutConstraint activateConstraints:@[
                [self.remote.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [self.remote.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            ]];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 3) {
            cell.textLabel.text = @"انسخ الموضوعين — ابعتهم لإنستنكت مرة واحدة";
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.textLabel.textColor = SANAD_ACCENT;
            return cell;
        }
        if (indexPath.row == 4) {
            cell.textLabel.text = @"انسخ أمر إعادة تشغيل الدايمون";
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.textLabel.textColor = SANAD_ACCENT;
            return cell;
        }
        BOOL cmd = indexPath.row == 1;
        NSString *topic = cmd ? self.cmdTopic : self.resTopic;
        NSString *title = cmd ? @"موضوع الأوامر" : @"موضوع النتايج";
        NSString *text = topic.length ? [NSString stringWithFormat:@"%@\n%@\nدوس للنسخ", title, topic]
                                      : [NSString stringWithFormat:@"%@\nلسه ماتولدش", title];
        NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:text];
        [attr addAttributes:@{NSFontAttributeName : [UIFont systemFontOfSize:13],
                              NSForegroundColorAttributeName : SANAD_MUTED}
                      range:NSMakeRange(0, title.length)];
        if (topic.length) {
            [attr addAttributes:@{NSFontAttributeName : [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightSemibold],
                                  NSForegroundColorAttributeName : SANAD_TEXT}
                          range:NSMakeRange(title.length + 1, topic.length)];
        }
        cell.textLabel.attributedText = attr;
        cell.textLabel.numberOfLines = 0;
        cell.selectionStyle = topic.length ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        return cell;
    }

    if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            self.levels.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:self.levels];
            [NSLayoutConstraint activateConstraints:@[
                [self.levels.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                [self.levels.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [self.levels.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            ]];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 1) {
            cell.textLabel.text = @"الأخطاء بس";
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.textLabel.textColor = SANAD_TEXT;
            self.errorsOnly.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:self.errorsOnly];
            [NSLayoutConstraint activateConstraints:@[
                [self.errorsOnly.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [self.errorsOnly.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            ]];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        cell.textLabel.text = @"انسخ أمر تشغيل الدايمون";
        cell.textLabel.font = [UIFont systemFontOfSize:15];
        cell.textLabel.textColor = SANAD_ACCENT;
        return cell;
    }

    if (indexPath.section == 3) {
        NSDictionary *f = self.files[(NSUInteger)indexPath.row];
        NSDateFormatter *df = [NSDateFormatter new];
        df.dateFormat = @"dd/MM HH:mm";
        NSDate *date = f[@"date"];
        NSString *meta = date ? [df stringFromDate:date]
                              : ([f[@"denied"] boolValue] ? @"موجود بس مفيش صلاحية — ملك root" : @"مش موجود");
        if (f[@"size"]) meta = [NSString stringWithFormat:@"%@ · %@ بايت", meta, f[@"size"]];
        NSString *text = [NSString stringWithFormat:@"%@\n%@", f[@"name"], meta];
        if (f[@"preview"]) text = [text stringByAppendingFormat:@"\n%@", f[@"preview"]];
        NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:text];
        [attr addAttributes:@{NSFontAttributeName : [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightSemibold],
                              NSForegroundColorAttributeName : SANAD_TEXT}
                      range:NSMakeRange(0, ((NSString *)f[@"name"]).length)];
        NSUInteger restStart = ((NSString *)f[@"name"]).length;
        [attr addAttributes:@{NSFontAttributeName : [UIFont systemFontOfSize:11],
                              NSForegroundColorAttributeName : SANAD_MUTED}
                      range:NSMakeRange(restStart, text.length - restStart)];
        cell.textLabel.attributedText = attr;
        cell.accessoryType = f[@"size"] ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
        cell.selectionStyle = f[@"size"] ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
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
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (indexPath.section == 1) {
        if (indexPath.row == 1) { [self copyTopic:self.cmdTopic label:@"موضوع الأوامر"]; return; }
        if (indexPath.row == 2) { [self copyTopic:self.resTopic label:@"موضوع النتايج"]; return; }
        if (indexPath.row == 4) {
            [UIPasteboard generalPasteboard].string = [self daemonRestartCommand];
            [self say:@"الأمر على الكليبورد. الزقه في تيرمنال كـ root مرة واحدة: بيعيد تشغيل الدايمون على النسخة الجديدة، وهي بتعمل مجلد التحكم بنفسها."];
            return;
        }
        if (indexPath.row == 3) {
            if (!self.cmdTopic.length || !self.resTopic.length) { [self say:@"الموضوعين لسه ماتولدوش."]; return; }
            [UIPasteboard generalPasteboard].string =
                [NSString stringWithFormat:@"موضوع الأوامر: %@\nموضوع النتايج: %@", self.cmdTopic, self.resTopic];
            [self say:@"الموضوعين على الكليبورد، ابعتهم لإنستنكت مرة واحدة. اللي يعرفهم يقدر يطلب الحالة ويفتح تطبيق من اللستة، ومش أكتر."];
            return;
        }
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 2) {
        [self copyRestartCommand];
        return;
    }
    if (indexPath.section == 3) {
        NSDictionary *f = self.files[(NSUInteger)indexPath.row];
        if (!f[@"size"]) {
            [self say:[NSString stringWithFormat:@"مفيش ملف %@ على الجهاز.", f[@"name"]]];
            return;
        }
        SanadFileViewController *vc = [[SanadFileViewController alloc] initWithPath:f[@"path"] title:f[@"name"]];
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }
    if (indexPath.section == 4) {
        NSDictionary *r = self.records[(NSUInteger)indexPath.row];
        NSData *d = [NSJSONSerialization dataWithJSONObject:r options:NSJSONWritingPrettyPrinted error:NULL];
        NSString *text = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        [self say:text ?: @"?"];
    }
}

@end
