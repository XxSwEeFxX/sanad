#import "SanadFileViewController.h"
#import "SanadTheme.h"

@interface SanadFileViewController ()
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) UITextView *text;
@end

@implementation SanadFileViewController

- (instancetype)initWithPath:(NSString *)path title:(NSString *)title {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _path = [path copy];
        self.title = title;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = SANAD_BG;

    _text = [[UITextView alloc] initWithFrame:CGRectZero];
    _text.translatesAutoresizingMaskIntoConstraints = NO;
    _text.backgroundColor = SANAD_BG;
    _text.textColor = SANAD_TEXT;
    _text.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _text.editable = NO;
    _text.selectable = YES;
    _text.textContainerInset = UIEdgeInsetsMake(12, 12, 24, 12);
    [self.view addSubview:_text];
    [NSLayoutConstraint activateConstraints:@[
        [_text.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_text.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_text.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_text.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"نسخ" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(copyAll)];

    _text.text = [self readTail];
}

/* The last 400 KB is plenty for a diagnostic and keeps a runaway log from
 * freezing the screen. */
- (NSString *)readTail {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:self.path];
    if (!fh) return [NSString stringWithFormat:@"مفيش ملف هنا:\n%@", self.path];
    NSString *text = nil;
    @try {
        unsigned long long size = [fh seekToEndOfFile];
        const unsigned long long window = 400 * 1024;
        [fh seekToFileOffset:size > window ? size - window : 0];
        NSData *data = [fh readDataToEndOfFile];
        text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!text) text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
        if (size > window && text.length) {
            text = [@"... [البداية اتقصّت]\n\n" stringByAppendingString:text];
        }
    } @catch (NSException *e) {
        text = [NSString stringWithFormat:@"مقدرتش أقرا الملف: %@", e.reason];
    }
    [fh closeFile];
    return text.length ? text : @"الملف فاضي.";
}

- (void)copyAll {
    [UIPasteboard generalPasteboard].string = self.text.text;
}

@end
