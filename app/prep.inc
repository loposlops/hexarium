/* ------------------------------------------------------------ prepare on phone */

/* Chestnut's preparation (libhexprep.a, Rust): an IPSW into a device folder, here on the phone. Its boots run on
 * copies of the engine library bundled for them (libqemu-prepN), on the JIT buffer this app took at launch.
 * Included by main.m. */
extern const char *hexprep_catalog(void);
extern int hexprep_create(const char *id, const char *ipsw, const char *out, const char *cache, const char *guest_tools,
                          const char *engines, uintptr_t jit_rw, uintptr_t jit_rx, size_t jit_size, bool jailbreak,
                          const char *language, void (*event)(const char *json, void *ctx), void *ctx);
extern void hexarium_jit_buffer(void **rw, void **rx, size_t *size);

@interface PrepController : UIViewController <UIDocumentPickerDelegate, NSURLSessionDownloadDelegate>
@property NSDictionary *entry;
@property UISwitch *jailbreak;
@property UILabel *head, *line;
@property UIProgressView *bar;
@property UIButton *download, *choose, *version;
@property NSInteger steps;
@property (copy) void (^done)(void);
@end

@implementation PrepController
- (NSArray<NSDictionary *> *)entries
{
    const char *c = hexprep_catalog();
    NSDictionary *cat = c ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:c length:strlen(c)] options:0 error:nil] : nil;
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *e in cat[@"entries"]) if ([e[@"product_type"] isEqual:@"iPhone3,1"]) [out addObject:e];
    return out;
}
- (UIButton *)btn:(NSString *)t filled:(BOOL)f action:(SEL)a
{
    UIButtonConfiguration *c = f ? UIButtonConfiguration.filledButtonConfiguration : UIButtonConfiguration.grayButtonConfiguration;
    c.title = t;
    c.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:nil];
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    [b.heightAnchor constraintEqualToConstant:50].active = YES;
    return b;
}
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = L(@"Prepare firmware", @"Подготовка прошивки");
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];
    for (NSDictionary *e in self.entries) if ([e[@"build"] isEqual:@"10B329"]) self.entry = e;
    if (!self.entry) self.entry = self.entries.lastObject;
    self.version = [self btn:@"" filled:NO action:@selector(pickVersion)];
    UILabel *jl = [UILabel new];
    jl.text = L(@"Jailbreak and Cydia", @"Джейлбрейк и Cydia");
    self.jailbreak = [UISwitch new];
    self.jailbreak.on = YES;
    UIStackView *jr = [[UIStackView alloc] initWithArrangedSubviews:@[ jl, self.jailbreak ]];
    self.download = [self btn:@"" filled:YES action:@selector(fetch)];
    self.choose = [self btn:L(@"Choose an IPSW in Files", @"Выбрать IPSW в «Файлах»") filled:NO action:@selector(pickFile)];
    self.head = [UILabel new];
    self.head.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    self.line = [UILabel new];
    self.line.font = [UIFont systemFontOfSize:14];
    self.line.textColor = UIColor.secondaryLabelColor;
    for (UILabel *l in @[ self.head, self.line ]) l.numberOfLines = 0;
    self.line.text = L(@"Done on this iPhone, no computer. It takes a while and about 4 GB free; keep the app open.",
                       @"Всё делается на этом iPhone, без компьютера. Это займёт время и около 4 ГБ свободного места; не закрывай приложение.");
    self.bar = [UIProgressView new];
    self.bar.hidden = YES;
    UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:@[ self.version, jr, self.download, self.choose, self.head, self.bar, self.line ]];
    s.axis = UILayoutConstraintAxisVertical;
    s.spacing = 14;
    s.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:s];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [s.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:20], [s.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-20],
        [s.topAnchor constraintEqualToAnchor:g.topAnchor constant:20] ]];
    [self show];
}
- (void)show
{
    if (!self.entry) { self.download.enabled = self.choose.enabled = NO; return; }
    UIButtonConfiguration *v = self.version.configuration;
    v.title = [NSString stringWithFormat:@"iPhone 4 · iOS %@ (%@)", self.entry[@"version"], self.entry[@"build"]];
    self.version.configuration = v;
    UIButtonConfiguration *d = self.download.configuration;
    d.title = [NSString stringWithFormat:L(@"Download from Apple (%lld MB) and prepare", @"Скачать у Apple (%lld МБ) и подготовить"),
               [self.entry[@"source"][@"bytes"] longLongValue] >> 20];
    self.download.configuration = d;
}
- (void)pickVersion
{
    UIAlertController *a = [UIAlertController alertControllerWithTitle:L(@"iOS version", @"Версия iOS") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSDictionary *e in self.entries)
        [a addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"iOS %@ (%@)", e[@"version"], e[@"build"]] style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) { self.entry = e; [self show]; }]];
    [a addAction:[UIAlertAction actionWithTitle:L(@"Cancel", @"Отмена") style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.sourceView = self.version;
    [self presentViewController:a animated:YES completion:nil];
}
- (void)close
{
    if (self.bar.hidden) [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)busy:(NSString *)head
{
    for (UIControl *c in @[ self.download, self.choose, self.version, self.jailbreak ]) c.enabled = NO;
    self.navigationItem.leftBarButtonItem.enabled = NO;
    self.bar.hidden = NO;
    self.head.text = head;
    UIApplication.sharedApplication.idleTimerDisabled = YES;
}
- (void)fail:(NSString *)msg
{
    for (UIControl *c in @[ self.download, self.choose, self.version, self.jailbreak ]) c.enabled = YES;
    self.navigationItem.leftBarButtonItem.enabled = YES;
    self.bar.hidden = YES;
    self.head.text = L(@"Not prepared", @"Не подготовлено");
    self.line.text = msg;
    UIApplication.sharedApplication.idleTimerDisabled = NO;
}
- (NSString *)ipswPath { return [docs(@"IPSW") stringByAppendingPathComponent:[self.entry[@"source"][@"url"] lastPathComponent]]; }
- (void)fetch
{
    NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:self.ipswPath error:nil];
    if (a && a.fileSize == [self.entry[@"source"][@"bytes"] unsignedLongLongValue]) { [self prepare:self.ipswPath]; return; }
    [self busy:L(@"Downloading the IPSW from Apple…", @"Скачиваю IPSW у Apple…")];
    NSURLSession *s = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.defaultSessionConfiguration delegate:self delegateQueue:NSOperationQueue.mainQueue];
    [[s downloadTaskWithURL:[NSURL URLWithString:self.entry[@"source"][@"url"]]] resume];
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)w totalBytesWritten:(int64_t)tw totalBytesExpectedToWrite:(int64_t)te
{
    if (te <= 0) return;
    self.bar.progress = (float)tw / te;
    self.line.text = [NSString stringWithFormat:L(@"%lld of %lld MB", @"%lld из %lld МБ"), tw >> 20, te >> 20];
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)u
{
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:docs(@"IPSW") withIntermediateDirectories:YES attributes:nil error:nil];
    [fm removeItemAtPath:self.ipswPath error:nil];
    NSError *e = nil;
    if (![fm moveItemAtURL:u toURL:[NSURL fileURLWithPath:self.ipswPath] error:&e]) { [self fail:e.localizedDescription]; return; }
    [self prepare:self.ipswPath];
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e
{
    if (e) [self fail:e.localizedDescription];
    [s finishTasksAndInvalidate];
}
- (void)pickFile
{
    UTType *ipsw = [UTType typeWithFilenameExtension:@"ipsw"];
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:ipsw ? @[ ipsw, UTTypeData ] : @[ UTTypeData ] asCopy:NO];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *u = urls.firstObject;
    [self busy:L(@"Copying the IPSW…", @"Копирую IPSW…")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [u startAccessingSecurityScopedResource];
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm createDirectoryAtPath:docs(@"IPSW") withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *dst = [docs(@"IPSW") stringByAppendingPathComponent:u.lastPathComponent];
        NSError *e = nil;
        bool ok = [u.path isEqual:dst];
        if (!ok) { [fm removeItemAtPath:dst error:nil]; ok = [fm copyItemAtPath:u.path toPath:dst error:&e]; }
        if (scoped) [u stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(), ^{ if (ok) [self prepare:dst]; else [self fail:e.localizedDescription]; });
    });
}
static void prep_event(const char *json, void *ctx)
{
    NSDictionary *e = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:nil];
    fprintf(stderr, "[prep] %s\n", json);
    PrepController *me = (__bridge PrepController *)ctx;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *k = e[@"event"];
        if ([k isEqual:@"begin"]) me.steps = [e[@"steps"] integerValue];
        else if ([k isEqual:@"step"])
            me.head.text = [NSString stringWithFormat:L(@"Step %ld of %ld: %@", @"Шаг %ld из %ld: %@"), (long)[e[@"index"] integerValue] + 1, (long)me.steps, e[@"name"]];
        else if ([k isEqual:@"progress"]) {
            me.bar.progress = [e[@"fraction"] floatValue];
            if ([e[@"detail"] length]) me.line.text = e[@"detail"];
        } else if ([k isEqual:@"error"]) me.line.text = e[@"message"];
    });
}
- (void)prepare:(NSString *)ipsw
{
    void *rw = NULL, *rx = NULL;
    size_t size = 0;
    hexarium_jit_buffer(&rw, &rx, &size);
    if (!size) { [self fail:L(@"JIT is off: start Hexarium through StikDebug.", @"JIT выключен: запусти Hexarium через StikDebug.")]; return; }
    [self busy:L(@"Preparing…", @"Готовлю…")];
    self.bar.progress = 0;
    NSString *fw = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks"];
    NSMutableData *engines = [NSMutableData data];
    for (int k = 1; k <= 3; k++) {
        const char *p = [fw stringByAppendingPathComponent:[NSString stringWithFormat:@"libqemu-prep%d.dylib", k]].fileSystemRepresentation;
        [engines appendBytes:p length:strlen(p) + 1];
    }
    [engines appendBytes:"" length:1];
    NSString *out = docs(@"Device.part");
    NSString *cache = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"Prep"];
    NSString *tools = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Guest/tools"];
    NSString *eid = self.entry[@"id"];
    NSString *lang = [NSLocale.preferredLanguages.firstObject componentsSeparatedByString:@"-"].firstObject ?: @"en";
    bool jb = self.jailbreak.on;
    [NSFileManager.defaultManager removeItemAtPath:out error:nil];
    freopen(docs(@"prep.log").fileSystemRepresentation, "w", stderr);
    setvbuf(stderr, NULL, _IOLBF, 0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int r = hexprep_create(eid.UTF8String, ipsw.fileSystemRepresentation, out.fileSystemRepresentation, cache.fileSystemRepresentation,
                               tools.fileSystemRepresentation, engines.bytes, (uintptr_t)rw, (uintptr_t)rx, size, jb, lang.UTF8String,
                               prep_event, (__bridge void *)self);
        dispatch_async(dispatch_get_main_queue(), ^{
            UIApplication.sharedApplication.idleTimerDisabled = NO;
            NSFileManager *fm = NSFileManager.defaultManager;
            if (r != 0) {
                [self fail:[NSString stringWithFormat:@"%@\n%@", self.line.text ?: @"", L(@"The details are in prep.log (Files › Hexarium).", @"Подробности в prep.log («Файлы» › Hexarium).")]];
                return;
            }
            [fm removeItemAtPath:docs(@"Device") error:nil];
            [fm removeItemAtPath:docs(@"State") error:nil];
            NSError *e = nil;
            if (![fm moveItemAtPath:out toPath:docs(@"Device") error:&e]) { [self fail:e.localizedDescription]; return; }
            self.bar.hidden = YES;
            self.head.text = L(@"Firmware ready", @"Прошивка готова");
            self.line.text = L(@"Close this and start iPhone 4.", @"Закрой это окно и запускай iPhone 4.");
            self.navigationItem.leftBarButtonItem.enabled = YES;
            if (self.done) self.done();
        });
    });
}
@end
