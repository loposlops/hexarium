/*
 * Hexarium JIT test: can this iPhone run code written at run time, through the memory layout the engine uses?
 * Protocol: StikDebug's universal.js, brk #0xf00d with the command in x16.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <errno.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <os/proc.h>
#include <setjmp.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/utsname.h>

/* Declared by hand: the iOS SDK refuses <mach/mach_vm.h>. */
extern kern_return_t mach_vm_remap(vm_map_t, mach_vm_address_t *, mach_vm_size_t, mach_vm_offset_t, int, vm_map_t,
                                   mach_vm_address_t, boolean_t, vm_prot_t *, vm_prot_t *, vm_inherit_t);
extern int csops(pid_t, unsigned int, void *, size_t);

#if __arm64__ && !TARGET_OS_SIMULATOR
__attribute__((naked, noinline)) static void *jit_prepare(void *addr, size_t len)
{
    __asm__("mov x16, #1\n brk #0xf00d\n ret");
}
__attribute__((naked, noinline)) static void jit_detach(void)
{
    __asm__("mov x16, #0\n brk #0xf00d\n ret");
}
#else
static void *jit_prepare(void *addr, size_t len) { return addr; }
static void jit_detach(void) {}
#endif

static bool traced(void)
{
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    struct kinfo_proc i = { 0 };
    size_t n = sizeof(i);
    return sysctl(mib, 4, &i, &n, NULL, 0) == 0 && (i.kp_proc.p_flag & P_TRACED);
}

static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

static sigjmp_buf jump;
static volatile sig_atomic_t armed;
static void on_signal(int sig)
{
    if (armed) { armed = 0; siglongjmp(jump, sig); }
    signal(sig, SIG_DFL);
    raise(sig);
}

@interface VC : UIViewController
@property UITextView *text;
@property UILabel *verdict;
@property UIButton *run;
@property NSMutableString *report;
@end

@implementation VC
- (NSString *)path { return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"jit-test.txt"]; }

- (void)add:(NSString *)line
{
    @synchronized (self) {
        [self.report appendFormat:@"%@\n", line];
        /* Saved before every step, so a crash still leaves the step's name behind. */
        [self.report writeToFile:self.path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *t = [self.report copy];
        dispatch_async(dispatch_get_main_queue(), ^{ self.text.text = t; });
    }
}

- (void)finish:(NSString *)v color:(UIColor *)c
{
    [self add:[NSString stringWithFormat:@"ИТОГ: %@", v]];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.verdict.text = v; self.verdict.textColor = c; self.run.enabled = YES;
    });
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:.04 green:.05 blue:.11 alpha:1];
    UIColor *amber = [UIColor colorWithRed:1 green:.71 blue:.28 alpha:1];
    self.verdict = [UILabel new];
    self.verdict.numberOfLines = 0;
    self.verdict.font = [UIFont systemFontOfSize:24 weight:UIFontWeightBold];
    self.verdict.textColor = UIColor.whiteColor;
    self.text = [UITextView new];
    self.text.editable = NO;
    self.text.backgroundColor = UIColor.clearColor;
    self.text.textColor = [UIColor colorWithWhite:.85 alpha:1];
    self.text.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    self.run = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.run setTitle:@"Запустить ещё раз" forState:UIControlStateNormal];
    [self.run addTarget:self action:@selector(start) forControlEvents:UIControlEventTouchUpInside];
    UIButton *copy = [UIButton buttonWithType:UIButtonTypeSystem];
    [copy setTitle:@"Скопировать отчёт" forState:UIControlStateNormal];
    [copy addTarget:self action:@selector(copyReport) forControlEvents:UIControlEventTouchUpInside];
    for (UIButton *b in @[ self.run, copy ]) { b.tintColor = amber; b.titleLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold]; }
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[ copy, self.run ]];
    buttons.distribution = UIStackViewDistributionFillEqually;
    UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:@[ self.verdict, self.text, buttons ]];
    s.axis = UILayoutConstraintAxisVertical;
    s.spacing = 16;
    s.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:s];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [s.topAnchor constraintEqualToAnchor:g.topAnchor constant:16], [s.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-16],
        [s.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:18], [s.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-18],
        [buttons.heightAnchor constraintEqualToConstant:48] ]];

    NSString *old = [NSString stringWithContentsOfFile:self.path encoding:NSUTF8StringEncoding error:nil];
    if (old.length && ![old containsString:@"ИТОГ:"]) {
        self.report = [NSMutableString stringWithFormat:@"%@", old];
        [self finish:@"❌ Прошлый запуск вылетел на последнем шаге" color:UIColor.systemRedColor];
    } else {
        [self start];
    }
}

- (void)copyReport { UIPasteboard.generalPasteboard.string = self.report; self.verdict.text = @"Отчёт скопирован, пришли его в чат"; }

- (void)start
{
    self.run.enabled = NO;
    self.verdict.textColor = UIColor.whiteColor;
    self.verdict.text = @"Проверяю… Если так дольше минуты, выбран не тот скрипт";
    self.report = [NSMutableString string];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        struct sigaction a = { .sa_handler = on_signal, .sa_flags = SA_NODEFER };
        for (NSNumber *n in @[ @SIGTRAP, @SIGBUS, @SIGSEGV, @SIGILL ]) sigaction(n.intValue, &a, NULL);
    });
    [NSThread detachNewThreadSelector:@selector(work) toTarget:self withObject:nil];
}

- (void)work
{
    @autoreleasepool {
        struct utsname u;
        uname(&u);
        uint32_t cs = 0;
        csops(getpid(), 0, &cs, sizeof(cs));
        [self add:[NSString stringWithFormat:@"Hexarium JIT test 1\n%s, iOS %@", u.machine, NSProcessInfo.processInfo.operatingSystemVersionString]];
        [self add:[NSString stringWithFormat:@"Процесс: %@", NSProcessInfo.processInfo.processName]];
        [self add:[NSString stringWithFormat:@"Отладчик: %@, CS_DEBUGGED: %@", traced() ? @"подключён" : @"нет", cs & 0x10000000 ? @"да" : @"нет"]];
        [self add:[NSString stringWithFormat:@"Доступно памяти: %zu МБ", os_proc_available_memory() >> 20]];
        if (!traced()) {
            [self finish:@"⚠️ Отладчик не подключён. Запусти через JIT" color:UIColor.systemOrangeColor];
            return;
        }
        int sig = sigsetjmp(jump, 1);
        if (sig) {
            [self finish:[NSString stringWithFormat:@"❌ Не вышло: сигнал %d (%s)", sig, strsignal(sig)] color:UIColor.systemRedColor];
            return;
        }
        armed = 1;
        bool ok = [self tryBuffer:(size_t)16 << 20 detach:false] && [self tryBuffer:(size_t)256 << 20 detach:true];
        armed = 0;
        if (ok) [self finish:@"✅ JIT работает" color:UIColor.systemGreenColor];
        else [self finish:@"❌ JIT не работает" color:UIColor.systemRedColor];
    }
}

/* The same steps as alloc_code_gen_buffer_splitwx_vmremap() in the engine. */
- (bool)tryBuffer:(size_t)size detach:(bool)detach
{
    [self add:[NSString stringWithFormat:@"\n— Буфер %zu МБ", size >> 20]];
    uint8_t *rw = mmap(NULL, size, PROT_READ | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (rw == MAP_FAILED) { [self add:[NSString stringWithFormat:@"mmap: %s", strerror(errno)]]; return false; }
    mach_vm_address_t rxa = 0;
    vm_prot_t cur, max;
    kern_return_t k = mach_vm_remap(mach_task_self(), &rxa, size, 0, VM_FLAGS_ANYWHERE, mach_task_self(),
                                    (mach_vm_address_t)rw, false, &cur, &max, VM_INHERIT_NONE);
    if (k) { [self add:[NSString stringWithFormat:@"vm_remap: %s", mach_error_string(k)]]; return false; }
    uint8_t *rx = (uint8_t *)rxa;
    if (mprotect(rx, size, PROT_READ | PROT_EXEC)) { [self add:[NSString stringWithFormat:@"mprotect rx: %s", strerror(errno)]]; return false; }

    [self add:@"1. Прошу отладчик разрешить буфер…"];
    double t = now();
    void *r = jit_prepare(rx, size);
    [self add:[NSString stringWithFormat:@"   ответ %@ за %.2f с", r == rx ? @"верный" : [NSString stringWithFormat:@"%p вместо %p", r, rx], now() - t]];
    if (r != rx) return false;
    if (mprotect(rw, size, PROT_READ | PROT_WRITE)) { [self add:[NSString stringWithFormat:@"mprotect rw: %s", strerror(errno)]]; return false; }

    [self add:@"2. Пишу и выполняю первую функцию…"];
    if (![self call:rw rx:rx at:0 add:42]) return false;
    [self add:@"   выполнена"];

    [self add:@"3. Новый код по всему буферу, 20000 раз…"];
    t = now();
    size_t step = (size / 20000) & ~(size_t)63;
    for (size_t i = 0; i < 20000; i++) if (![self call:rw rx:rx at:i * step add:i & 4095]) return false;
    [self add:[NSString stringWithFormat:@"   готово за %.0f мс", (now() - t) * 1000]];

    [self add:@"4. Переписываю один и тот же код, 20000 раз…"];
    t = now();
    for (size_t i = 0; i < 20000; i++) if (![self call:rw rx:rx at:64 add:i & 4095]) return false;
    [self add:[NSString stringWithFormat:@"   готово за %.0f мс", (now() - t) * 1000]];

    if (detach) {
        [self add:@"5. Отпускаю отладчик и выполняю снова…"];
        jit_detach();
        [self add:[NSString stringWithFormat:@"   отладчик: %@", traced() ? @"подключён" : @"отключён"]];
        for (size_t i = 0; i < 1000; i++) if (![self call:rw rx:rx at:i * step add:(i + 7) & 4095]) return false;
        static const uint32_t loop[] = { 0xD2800001, 0x8B000021, 0xF1000400, 0x54FFFFC1, 0xAA0103E0, 0xD65F03C0 };
        memcpy(rw, loop, sizeof(loop));
        sys_icache_invalidate(rx, sizeof(loop));
        uint64_t n = 2000000000ull;
        t = now();
        uint64_t sum = ((uint64_t (*)(uint64_t))rx)(n);
        [self add:[NSString stringWithFormat:@"   код работает без отладчика\n   скорость: %.1f млрд команд/с, сумма %@", n * 3 / (now() - t) / 1e9, sum == n * (n + 1) / 2 ? @"верна" : @"НЕВЕРНА"]];
        if (sum != n * (n + 1) / 2) return false;
    }
    munmap(rx, size);
    munmap(rw, size);
    return true;
}

- (bool)call:(uint8_t *)rw rx:(uint8_t *)rx at:(size_t)off add:(uint32_t)imm
{
    uint32_t code[2] = { 0x11000000 | imm << 10, 0xD65F03C0 };   /* add w0, w0, #imm; ret */
    memcpy(rw + off, code, sizeof(code));
    sys_icache_invalidate(rx + off, sizeof(code));
    int got = ((int (*)(int))(rx + off))(1000);
    if (got == 1000 + (int)imm) return true;
    [self add:[NSString stringWithFormat:@"   неверный ответ %d вместо %d", got, 1000 + imm]];
    return false;
}
@end

@interface App : UIResponder <UIApplicationDelegate>
@property (strong) UIWindow *window;
@end
@implementation App
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o
{
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.window.rootViewController = [VC new];
    [self.window makeKeyAndVisible];
    return YES;
}
@end
int main(int argc, char **argv) { @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"App"); } }
