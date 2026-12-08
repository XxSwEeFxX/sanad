/* SanadChatViewController.m -- the app's face: a chat with سند.
 *
 * The card at the top is the daemon's account of what was in front before this
 * app came up: the newest frontmost.change record in sanad.jsonl whose target
 * is not this app. state.json cannot be used, because while he is looking at
 * the app the app is the frontmost app. The words you type go to the daemon
 * through inbox/ and its answer comes back through out/. When the daemon is
 * down the screen still works and says so in one line.
 */
#import "SanadChatViewController.h"
#import "SanadDaemon.h"
#import "SanadNames.h"
#import "SanadTheme.h"

@interface SanadBubbleCell : UITableViewCell
@property (nonatomic, strong) UIView *bubble;
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, strong) NSLayoutConstraint *leading;
@property (nonatomic, strong) NSLayoutConstraint *trailing;
@end

@implementation SanadBubbleCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.contentView.backgroundColor = [UIColor clearColor];
    self.selectionStyle = UITableViewCellSelectionStyleNone;

    _bubble = [UIView new];
    _bubble.translatesAutoresizingMaskIntoConstraints = NO;
    _bubble.layer.cornerRadius = SANAD_CARD_RADIUS;
    _bubble.layer.cornerCurve = kCACornerCurveContinuous;
    [self.contentView addSubview:_bubble];

    _label = [UILabel new];
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    _label.numberOfLines = 0;
    _label.font = [UIFont systemFontOfSize:16];
    _label.textColor = SANAD_TEXT;
    [_bubble addSubview:_label];

    _leading = [_bubble.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16];
    _trailing = [_bubble.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16];
    [NSLayoutConstraint activateConstraints:@[
        [_bubble.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4],
        [_bubble.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-4],
        [_bubble.widthAnchor constraintLessThanOrEqualToAnchor:self.contentView.widthAnchor multiplier:0.80],
        [_label.topAnchor constraintEqualToAnchor:_bubble.topAnchor constant:12],
        [_label.bottomAnchor constraintEqualToAnchor:_bubble.bottomAnchor constant:-12],
        [_label.leadingAnchor constraintEqualToAnchor:_bubble.leadingAnchor constant:14],
        [_label.trailingAnchor constraintEqualToAnchor:_bubble.trailingAnchor constant:-14],
    ]];
    return self;
}

- (void)configureWithText:(NSString *)text role:(NSString *)role {
    BOOL mine = [role isEqualToString:@"user"];
    self.label.text = text;
    self.label.textAlignment = NSTextAlignmentRight;
    self.bubble.backgroundColor = mine ? SANAD_ACCENT : SANAD_CARD;
    self.label.textColor = SANAD_TEXT;
    self.leading.active = !mine;
    self.trailing.active = mine;
}

@end

@interface SanadChatViewController () <UITableViewDataSource, UITextFieldDelegate>
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) UIView *statusPill;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIView *frontCard;
@property (nonatomic, strong) UILabel *frontTitle;
@property (nonatomic, strong) UILabel *frontValue;
@property (nonatomic, strong) UIButton *openWhatsApp;
@property (nonatomic, strong) UITextField *field;
@property (nonatomic, strong) UIButton *orb;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *messages;
@property (nonatomic, strong) NSTimer *timer;
@end

@implementation SanadChatViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = SANAD_BG;
    self.view.semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;
    self.title = @"سند";
    /* The way out to a real answer. It is always there, because he may choose it
     * at any point, and it says plainly that the answer arrives in WhatsApp. */
    UIBarButtonItem *contact = [[UIBarButtonItem alloc] initWithTitle:@"اتصل بإنستنكت"
                                                              style:UIBarButtonItemStylePlain
                                                             target:self
                                                             action:@selector(contactInstinctTapped)];
    contact.tintColor = SANAD_ACCENT;
    self.navigationItem.rightBarButtonItem = contact;
    _messages = [NSMutableArray array];

    _statusPill = [UIView new];
    _statusPill.translatesAutoresizingMaskIntoConstraints = NO;
    _statusPill.backgroundColor = SANAD_CARD;
    _statusPill.layer.cornerRadius = 14;
    [_statusPill addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openConsole)]];
    [self.view addSubview:_statusPill];

    _statusLabel = [UILabel new];
    _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _statusLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    [_statusPill addSubview:_statusLabel];

    _frontCard = [UIView new];
    _frontCard.translatesAutoresizingMaskIntoConstraints = NO;
    _frontCard.backgroundColor = SANAD_CARD;
    _frontCard.layer.cornerRadius = SANAD_CARD_RADIUS;
    _frontCard.layer.cornerCurve = kCACornerCurveContinuous;
    [self.view addSubview:_frontCard];

    _frontTitle = [UILabel new];
    _frontTitle.translatesAutoresizingMaskIntoConstraints = NO;
    _frontTitle.text = @"قدامك دلوقتي";
    _frontTitle.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    _frontTitle.textColor = SANAD_MUTED;
    _frontTitle.textAlignment = NSTextAlignmentRight;
    [_frontCard addSubview:_frontTitle];

    _frontValue = [UILabel new];
    _frontValue.translatesAutoresizingMaskIntoConstraints = NO;
    _frontValue.text = @"—";
    _frontValue.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _frontValue.textColor = SANAD_TEXT;
    _frontValue.textAlignment = NSTextAlignmentRight;
    [_frontCard addSubview:_frontValue];

    _openWhatsApp = [UIButton buttonWithType:UIButtonTypeSystem];
    _openWhatsApp.translatesAutoresizingMaskIntoConstraints = NO;
    [_openWhatsApp setTitle:@"افتح واتساب" forState:UIControlStateNormal];
    _openWhatsApp.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [_openWhatsApp setTitleColor:SANAD_ACCENT forState:UIControlStateNormal];
    _openWhatsApp.layer.borderColor = [SANAD_ACCENT colorWithAlphaComponent:0.45].CGColor;
    _openWhatsApp.layer.borderWidth = 1.0;
    _openWhatsApp.layer.cornerRadius = 15;
    [_openWhatsApp addTarget:self action:@selector(openWhatsAppTapped) forControlEvents:UIControlEventTouchUpInside];
    [_frontCard addSubview:_openWhatsApp];

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _table.translatesAutoresizingMaskIntoConstraints = NO;
    _table.backgroundColor = [UIColor clearColor];
    _table.separatorStyle = UITableViewCellSeparatorStyleNone;
    _table.dataSource = self;
    _table.rowHeight = UITableViewAutomaticDimension;
    _table.estimatedRowHeight = 64;
    _table.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [_table registerClass:[SanadBubbleCell class] forCellReuseIdentifier:@"bubble"];
    [self.view addSubview:_table];

    UIView *inputBar = [UIView new];
    inputBar.translatesAutoresizingMaskIntoConstraints = NO;
    inputBar.backgroundColor = SANAD_FIELD;
    inputBar.layer.cornerRadius = SANAD_FIELD_HEIGHT / 2.0;
    inputBar.layer.cornerCurve = kCACornerCurveContinuous;
    [self.view addSubview:inputBar];

    _field = [UITextField new];
    _field.translatesAutoresizingMaskIntoConstraints = NO;
    _field.textColor = SANAD_TEXT;
    _field.font = [UIFont systemFontOfSize:16];
    _field.delegate = self;
    _field.returnKeyType = UIReturnKeySend;
    _field.textAlignment = NSTextAlignmentRight;
    _field.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"اكتب أو اتكلم..."
                                                                  attributes:@{NSForegroundColorAttributeName : SANAD_MUTED}];
    [inputBar addSubview:_field];

    UIButton *mic = [UIButton buttonWithType:UIButtonTypeSystem];
    mic.translatesAutoresizingMaskIntoConstraints = NO;
    [mic setImage:[UIImage systemImageNamed:@"mic.fill"] forState:UIControlStateNormal];
    mic.tintColor = SANAD_MUTED;
    [mic addTarget:self action:@selector(micTapped) forControlEvents:UIControlEventTouchUpInside];
    [inputBar addSubview:mic];

    _orb = [UIButton buttonWithType:UIButtonTypeCustom];
    _orb.translatesAutoresizingMaskIntoConstraints = NO;
    _orb.backgroundColor = SANAD_ACCENT;
    _orb.layer.cornerRadius = SANAD_ORB / 2.0;
    _orb.layer.shadowColor = SANAD_ACCENT.CGColor;
    _orb.layer.shadowOpacity = 0.45;
    _orb.layer.shadowRadius = 14;
    _orb.layer.shadowOffset = CGSizeMake(0, 6);
    [_orb setImage:[UIImage systemImageNamed:@"arrow.up"] forState:UIControlStateNormal];
    _orb.tintColor = [UIColor whiteColor];
    [_orb addTarget:self action:@selector(send) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_orb];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_statusPill.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_statusPill.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_statusPill.heightAnchor constraintEqualToConstant:28],
        [_statusLabel.leadingAnchor constraintEqualToAnchor:_statusPill.leadingAnchor constant:14],
        [_statusLabel.trailingAnchor constraintEqualToAnchor:_statusPill.trailingAnchor constant:-14],
        [_statusLabel.centerYAnchor constraintEqualToAnchor:_statusPill.centerYAnchor],

        [_frontCard.topAnchor constraintEqualToAnchor:_statusPill.bottomAnchor constant:10],
        [_frontCard.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [_frontCard.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],

        [_frontTitle.topAnchor constraintEqualToAnchor:_frontCard.topAnchor constant:12],
        [_frontTitle.leadingAnchor constraintEqualToAnchor:_frontCard.leadingAnchor constant:16],
        [_frontTitle.trailingAnchor constraintEqualToAnchor:_frontCard.trailingAnchor constant:-16],

        [_frontValue.topAnchor constraintEqualToAnchor:_frontTitle.bottomAnchor constant:2],
        [_frontValue.leadingAnchor constraintEqualToAnchor:_frontCard.leadingAnchor constant:16],
        [_frontValue.trailingAnchor constraintEqualToAnchor:_openWhatsApp.leadingAnchor constant:-12],

        [_openWhatsApp.centerYAnchor constraintEqualToAnchor:_frontValue.centerYAnchor],
        [_openWhatsApp.trailingAnchor constraintEqualToAnchor:_frontCard.trailingAnchor constant:-16],
        [_openWhatsApp.widthAnchor constraintEqualToConstant:110],
        [_openWhatsApp.heightAnchor constraintEqualToConstant:30],
        [_openWhatsApp.bottomAnchor constraintEqualToAnchor:_frontCard.bottomAnchor constant:-12],

        [_table.topAnchor constraintEqualToAnchor:_frontCard.bottomAnchor constant:10],
        [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_table.bottomAnchor constraintEqualToAnchor:inputBar.topAnchor constant:-8],

        [inputBar.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [inputBar.trailingAnchor constraintEqualToAnchor:_orb.leadingAnchor constant:-12],
        [inputBar.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10],
        [inputBar.heightAnchor constraintEqualToConstant:SANAD_FIELD_HEIGHT],

        [_field.leadingAnchor constraintEqualToAnchor:inputBar.leadingAnchor constant:16],
        [_field.trailingAnchor constraintEqualToAnchor:mic.leadingAnchor constant:-8],
        [_field.centerYAnchor constraintEqualToAnchor:inputBar.centerYAnchor],

        [mic.trailingAnchor constraintEqualToAnchor:inputBar.trailingAnchor constant:-14],
        [mic.centerYAnchor constraintEqualToAnchor:inputBar.centerYAnchor],
        [mic.widthAnchor constraintEqualToConstant:24],
        [mic.heightAnchor constraintEqualToConstant:24],

        [_orb.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [_orb.centerYAnchor constraintEqualToAnchor:inputBar.centerYAnchor],
        [_orb.widthAnchor constraintEqualToConstant:SANAD_ORB],
        [_orb.heightAnchor constraintEqualToConstant:SANAD_ORB],
    ]];

    [self addMessage:@"أنا سند. لسه في أول يوم ليّا، فكل حاجة بتكتبها بتروح للديمون وبترجعلي منه."
                role:@"daemon"];
    /* said once, so a canned echo never reads as a broken model */
    [self addMessage:@"قبل ما نبدأ: لسه مفيش موديل ورايا، فأي رد مني دلوقتي هو اللي الديمون شايفه، مش كلام مني. لو عايز رد حقيقي، دوس «اتصل بإنستنكت» فوق والكلام هيكمل في واتساب."
                role:@"daemon"];
    [self refresh];
    _timer = [NSTimer scheduledTimerWithTimeInterval:1.5 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
}

- (void)dealloc { [_timer invalidate]; }

- (void)addMessage:(NSString *)text role:(NSString *)role {
    [self.messages addObject:@{@"text" : text ?: @"", @"role" : role ?: @"daemon"}];
    [self.table reloadData];
    if (self.messages.count) {
        [self.table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:self.messages.count - 1 inSection:0]
                          atScrollPosition:UITableViewScrollPositionBottom animated:YES];
    }
}

- (void)refresh {
    SanadDaemon *d = [SanadDaemon shared];
    SanadDaemonStatus status = [d status];
    /* the version is the one the daemon itself wrote in boot.json, so the pill
     * and the console never disagree about what is on the phone */
    NSString *ver = [d boot][@"version"];
    if (status == SanadDaemonStatusUp) {
        self.statusLabel.text = ver.length ? [NSString stringWithFormat:@"الدايمون شغال · %@", ver] : @"الدايمون شغال";
        self.statusLabel.textColor = SANAD_OK;
    } else if (status == SanadDaemonStatusUnknown) {
        self.statusLabel.text = @"مش متأكد من الدايمون، دوس تشوف";
        self.statusLabel.textColor = SANAD_MUTED;
    } else {
        self.statusLabel.text = @"الدايمون مش شغال";
        self.statusLabel.textColor = SANAD_WARN;
    }

    [self showLastFront];
}

/* The newest record whose target is not this app. That is the daemon's own
 * account of where he was, which is the thing worth showing: a value the app
 * could not have written itself. */
- (void)showLastFront {
    SanadDaemon *d = [SanadDaemon shared];
    NSDictionary *front = [d lastFrontNotSelf];
    if (!front) {
        self.frontTitle.text = @"قدامك دلوقتي";
        self.frontValue.text = [d isAlive] ? @"مفيش سجل لسه" : @"—";
        self.frontValue.textColor = SANAD_MUTED;
        return;
    }
    NSString *bid = front[@"bundleId"];
    NSString *daemonName = front[@"name"];
    NSString *shown = [SanadNames arabicNameForBundle:bid];
    if (!shown.length) shown = daemonName.length ? daemonName : bid;
    self.frontTitle.text = [NSString stringWithFormat:@"قدامك دلوقتي · %@", [self clockOf:front[@"ts"]]];
    self.frontValue.text = shown;
    self.frontValue.textColor = SANAD_TEXT;
}

- (NSString *)clockOf:(id)ts {
    if (![ts isKindOfClass:[NSString class]] || [(NSString *)ts length] < 16) return @"؟";
    NSString *stamp = (NSString *)ts;
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"yyyy-MM-dd";
    NSString *today = [df stringFromDate:[NSDate date]];
    NSString *hhmm = [stamp substringWithRange:NSMakeRange(11, 5)];
    if ([[stamp substringToIndex:10] isEqualToString:today]) return hhmm;
    return [NSString stringWithFormat:@"%@ %@", [stamp substringWithRange:NSMakeRange(5, 5)], hhmm];
}

- (void)openConsole {
    if ([self.tabBarController.viewControllers count] > 1) self.tabBarController.selectedIndex = 1;
}

/* WhatsApp with the chat with Instinct open and what he typed already in the
 * message box. The reply comes there, and the chat says so before it opens. */
- (void)contactInstinctTapped {
    static NSString *const instinctNumber = @"16508702892";
    NSString *text = [self.field.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    NSMutableString *urlText = [NSMutableString stringWithFormat:@"whatsapp://send?phone=%@", instinctNumber];
    if (text.length) {
        NSMutableCharacterSet *allowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
        [allowed removeCharactersInString:@"&=?#+"];
        NSString *encoded = [text stringByAddingPercentEncodingWithAllowedCharacters:allowed];
        if (encoded.length) [urlText appendFormat:@"&text=%@", encoded];
    }

    NSURL *url = [NSURL URLWithString:urlText];
    if (!url || ![[UIApplication sharedApplication] canOpenURL:url]) {
        [self addMessage:@"واتساب مش متثبت على الجهاز، فمش عارف أفتحلك الشات." role:@"daemon"];
        return;
    }
    [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    [self addMessage:@"فاتحلك واتساب على شات إنستنكت، واللي كتبته هناك. الرد هييجي في واتساب، مش هنا."
                role:@"daemon"];
}

- (void)openWhatsAppTapped {
    NSURL *url = [NSURL URLWithString:@"whatsapp://app"];
    UIApplication *app = [UIApplication sharedApplication];
    if ([app canOpenURL:url]) {
        [app openURL:url options:@{} completionHandler:nil];
        if (![[SanadDaemon shared] isAlive]) {
            [self addMessage:@"فتحت واتساب. الدايمون مش شغال فمش هعرف أقولك شفته." role:@"daemon"];
        }
    } else {
        [self addMessage:@"واتساب مش متثبت على الجهاز." role:@"daemon"];
    }
}

- (void)send {
    NSString *text = [self.field.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) return;
    [self addMessage:text role:@"user"];
    self.field.text = @"";

    SanadDaemon *d = [SanadDaemon shared];
    if ([d status] == SanadDaemonStatusDown) {
        [self addMessage:[NSString stringWithFormat:@"الدايمون مش شغال: %@", [d downReason] ?: @"مفيش إشارة منه"]
                    role:@"daemon"];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [d ping:^(NSDictionary *reply) {
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        if ([reply[@"ok"] boolValue]) {
            /* the same record the card uses, so the card and the reply cannot
             * disagree about where he was */
            NSDictionary *front = [[SanadDaemon shared] lastFrontNotSelf];
            NSString *text;
            if (front) {
                NSString *bid = front[@"bundleId"];
                NSString *name = [SanadNames arabicNameForBundle:bid];
                if (!name.length) name = ((NSString *)front[@"name"]).length ? front[@"name"] : bid;
                text = [NSString stringWithFormat:@"الديمون سمعني. آخر تطبيق شافه: %@ · %@",
                        name, [self2 clockOf:front[@"ts"]]];
            } else {
                text = @"الديمون سمعني، بس لسه مفيش سجل لتطبيق تاني عنده.";
            }
            [self2 addMessage:text role:@"daemon"];
            [self2 showLastFront];
        } else {
            NSString *code = reply[@"error"] ?: @"?";
            if ([code isEqualToString:@"no-inbox"] || [code isEqualToString:@"inbox-refused"]) {
                [self2 addMessage:@"الدايمون شغال، بس مفيش inbox على الجهاز، يعني الـ deb اللي متثبت 0.2.0. نزّل 0.2.1 عشان أقدر أوصله أوامر."
                            role:@"daemon"];
            } else if ([code isEqualToString:@"no-reply"]) {
                [self2 addMessage:@"الدايمون لسه ماردّش. مش معناه إنه واقع: هو بيسأل عن التطبيق اللي قدامك بين كل أمر والتاني، والرد ممكن يتأخر. ابعت تاني."
                            role:@"daemon"];
            } else {
                [self2 addMessage:[NSString stringWithFormat:@"مفيش رد: %@", code] role:@"daemon"];
            }
        }
    }];
}

- (void)micTapped {
    [self addMessage:@"الصوت لسه مش متوصل. المايك هيفتح مع الموديل." role:@"daemon"];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self send];
    return YES;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.messages.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    SanadBubbleCell *cell = [tableView dequeueReusableCellWithIdentifier:@"bubble" forIndexPath:indexPath];
    NSDictionary *m = self.messages[(NSUInteger)indexPath.row];
    [cell configureWithText:m[@"text"] role:m[@"role"]];
    return cell;
}

@end
