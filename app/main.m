/* Hexarium: the app around the emulator. SPDX-License-Identifier: GPL-2.0-only */
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <os/proc.h>
#include <errno.h>
#include <pthread.h>
#include <zlib.h>
#import <CoreMotion/CoreMotion.h>
#import <Photos/Photos.h>
#import <AVFoundation/AVFoundation.h>
#import <IOSurface/IOSurfaceRef.h>
#include <stdatomic.h>
#include <sys/sysctl.h>
#include "qemu-ios-ui.h"

static NSString *L(NSString *en, NSString *ru)
{
    return [NSLocale.preferredLanguages.firstObject hasPrefix:@"ru"] ? ru : en;
}
static NSString *docs(NSString *name)
{
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:name];
}
static bool traced(void)
{
#if TARGET_OS_SIMULATOR
    return false;
#else
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    struct kinfo_proc i = { 0 };
    size_t n = sizeof(i);
    return sysctl(mib, 4, &i, &n, NULL, 0) == 0 && (i.kp_proc.p_flag & P_TRACED);
#endif
}
/* JIT is possible once a debugger has attached: on iOS 26+ it stays (StikDebug's script), before that it may
 * already have left, but the process stays marked as debugged. */
extern int csops(pid_t, unsigned int, void *, size_t);
static bool jit_possible(void)
{
#if TARGET_OS_SIMULATOR
    return false;
#else
    uint32_t cs = 0;
    return traced() || (csops(getpid(), 0, &cs, sizeof(cs)) == 0 && (cs & 0x10000000 /* CS_DEBUGGED */));
#endif
}
/* QEMU option values escape a comma by doubling it. */
static NSString *esc(NSString *s) { return [s stringByReplacingOccurrencesOfString:@"," withString:@",,"]; }
static NSString *tail(NSString *path, NSUInteger max)
{
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (d.length > max) d = [d subdataWithRange:NSMakeRange(d.length - max, max)];
    /* Serial output is not always valid UTF-8. */
    return d ? ([[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding]) : @"";
}

static UIColor *amber, *ink, *panel;

/* From our patched engine: takes the JIT buffer, then releases the debugger. */
extern int hexarium_jit_prepare(size_t size);
static enum { JIT_OFF, JIT_WAITING, JIT_ON, JIT_FAILED } jit;
static int jit_step;

/* ------------------------------------------------------------------ firmware */

/*
 * Documents/Device      what the person imported, never written to: kboot.bin, nor.bin, nand/ ...
 * Documents/State       this phone's own storage, an instant APFS clone made on the first start
 */
@interface Firmware : NSObject
@end
@implementation Firmware
+ (NSString *)rootIn:(NSString *)dir depth:(int)depth
{
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"kboot.bin"]] && [fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"nand"]]) return dir;
    if (depth) for (NSString *n in [fm contentsOfDirectoryAtPath:dir error:nil]) {
        NSString *p = [dir stringByAppendingPathComponent:n];
        BOOL isDir = NO;
        if ([n isEqual:@"State"] || ![fm fileExistsAtPath:p isDirectory:&isDir] || !isDir) continue;
        NSString *r = [self rootIn:p depth:depth - 1];
        if (r) return r;
    }
    return nil;
}
+ (NSString *)root { return [self rootIn:docs(@"") depth:3]; }
+ (NSDictionary *)json:(NSString *)name
{
    NSData *d = [NSData dataWithContentsOfFile:[self.root stringByAppendingPathComponent:name]];
    id o = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [o isKindOfClass:NSDictionary.class] ? o : nil;
}
+ (NSArray<NSString *> *)arguments:(NSError **)e
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = self.root, *state = docs(@"State"), *nand = [root stringByAppendingPathComponent:@"nand"];
    if (![fm createDirectoryAtPath:state withIntermediateDirectories:YES attributes:nil error:e]) return nil;
    NSString *nor = [state stringByAppendingPathComponent:@"nor.bin"], *baseNor = [root stringByAppendingPathComponent:@"nor.bin"];
    if (![fm fileExistsAtPath:nor]) {
        if ([fm fileExistsAtPath:baseNor]) { if (![fm copyItemAtPath:baseNor toPath:nor error:e]) return nil; }
        else {
            NSMutableData *d = [NSMutableData dataWithLength:1 << 20];
            memset(d.mutableBytes, 0xff, d.length);
            if (![d writeToFile:nor options:0 error:e]) return nil;
        }
    }
    NSMutableString *m = [NSMutableString stringWithFormat:@"iPhone-4,kboot=%@,nor-rw=%@", esc([root stringByAppendingPathComponent:@"kboot.bin"]), esc(nor)];
    /* As Chestnut boots an iPhone 4: the prepared store stays as it is, and this phone's writes go to an overlay. */
    NSString *over = [state stringByAppendingPathComponent:@"overlay"], *oldClone = [state stringByAppendingPathComponent:@"nand"];
    if ([fm fileExistsAtPath:oldClone]) [fm removeItemAtPath:oldClone error:nil];   /* left by build 7 */
    if (![fm createDirectoryAtPath:over withIntermediateDirectories:YES attributes:nil error:e]) return nil;
    [m appendFormat:@",nand=%@,nand-overlay=%@,baseband=on", esc(nand), esc(over)];
    id die = [self json:@"identity.json"][@"die-id"];
    if ([die isKindOfClass:NSArray.class]) die = [die componentsJoinedByString:@":"];
    if ([die isKindOfClass:NSString.class] && [die length]) [m appendFormat:@",die-id=%@", esc(die)];
    /* The machine properties the preparation recorded, the ones Chestnut passes on. */
    NSMutableArray *sim = [NSMutableArray array];
    NSDictionary *mo = [self json:@"device.lock.json"][@"machine"];
    if ([mo isKindOfClass:NSDictionary.class]) for (NSString *k in mo) {
        id v = mo[k];
        if (![@[ @"wifi-mac", @"bt-mac", @"ecid", @"aes-uid", @"rtc-epoch", @"imei", @"imsi", @"iccid" ] containsObject:k]) continue;
        NSString *t = [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID() ? ([v boolValue] ? @"on" : @"off") : [v description];
        if (!t.length) continue;
        if ([k isEqual:@"imsi"] || [k isEqual:@"iccid"]) [sim addObjectsFromArray:@[ @"-global", [NSString stringWithFormat:@"ios-baseband.%@=%@", k, t] ]];
        else [m appendFormat:@",%@=%@", k, esc(t)];
    }
    NSMutableArray *a = [@[ @"-M", m, @"-display", @"none", @"-no-shutdown", @"-audio", @"driver=none", @"-monitor", @"none",
                            @"-serial", [@"file:" stringByAppendingString:docs(@"serial.log")] ] mutableCopy];
    [a addObjectsFromArray:sim];
    [a addObjectsFromArray:@[ @"-global", @"ios-baseband.carrier=Hexarium" ]];
    /* Optional extra engine arguments, one per line. */
    NSString *extra = [NSString stringWithContentsOfFile:docs(@"args.txt") encoding:NSUTF8StringEncoding error:nil];
    for (NSString *l in [extra componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) if (l.length) [a addObject:l];
    return a;
}
@end

/* -------------------------------------------------------------------- engine */

static bool engine_used;
static void (^engine_ended)(int);

static void *engine_thread(void *arg)
{
    NSArray<NSString *> *a = CFBridgingRelease(arg);
    fprintf(stderr, "[hexarium] engine thread started\n");
    char **argv = calloc(a.count + 1, sizeof(char *));
    for (NSUInteger i = 0; i < a.count; i++) argv[i] = strdup(a[i].UTF8String);
    int r = qemu_ios_main((int)a.count, argv);
    dispatch_async(dispatch_get_main_queue(), ^{ if (engine_ended) engine_ended(r); });
    return NULL;
}
static void engine_start(NSArray<NSString *> *args)
{
    engine_used = true;
    [@"" writeToFile:docs(@"serial.log") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    freopen(docs(@"engine.log").fileSystemRepresentation, "w", stderr);
    dup2(fileno(stderr), STDOUT_FILENO);
    setvbuf(stderr, NULL, _IOLBF, 0);
    /* iOS refuses code pages unless the buffer is mapped twice and the debugger has approved it: split-wx=on. */
    NSArray *all = [@[ @"hexarium", @"-accel", @"tcg,split-wx=on,tb-size=256" ] arrayByAddingObjectsFromArray:args];
    fprintf(stderr, "[hexarium] %s\n", [all componentsJoinedByString:@" "].UTF8String);
    pthread_attr_t at;
    pthread_t t;
    pthread_attr_init(&at);
    pthread_attr_setstacksize(&at, 8 << 20);
    pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
    pthread_create(&t, &at, engine_thread, (void *)CFBridgingRetain(all));
}

/* ------------------------------------------------- guest agent, clipboard, shared folder */

/* From the engine (contrib/macos-app/qemu-macos-extras.h): the agent inside Chestnut's iOS 6 and its pasteboard. */
extern bool qemu_ios_agent_request(const char *request);
extern void qemu_ios_agent_cancel(const char *id);
extern char *qemu_ios_agent_result(void);
extern void qemu_ios_agent_free_result(char *result);
extern int qemu_ios_agent_status(void);
extern void qemu_ios_ui_paste(const char *utf8);
extern char *qemu_ios_ui_guest_pasteboard(uint64_t *serial);

static dispatch_queue_t agent_queue;
static unsigned agent_seq;
static NSString *const guest_shared = @"/var/mobile/Media/Hexarium";

/* One request to the agent, run on agent_queue: "id op args\n<base64 body>" in, "id status\n<base64 body>" out. */
static NSData *agent_call(NSString *op, NSString *arg, NSData *body, int *status)
{
    *status = -1000;
    if (qemu_ios_agent_status() != 1) return nil;
    NSString *ident = [NSString stringWithFormat:@"hexarium-%u", ++agent_seq];
    NSString *req = [NSString stringWithFormat:@"%@ %@%@\n%@", ident, op, arg.length ? [@" " stringByAppendingString:arg] : @"",
                     [body ?: [NSData data] base64EncodedStringWithOptions:0]];
    if (!qemu_ios_agent_request(req.UTF8String)) { *status = -1001; return nil; }
    for (int i = 0; i < 3000; i++) {           /* 60 s */
        char *raw = qemu_ios_agent_result();
        if (!raw) { usleep(20000); continue; }
        NSString *reply = [NSString stringWithUTF8String:raw];
        qemu_ios_agent_free_result(raw);
        NSRange nl = [reply rangeOfString:@"\n"], sp = [reply rangeOfString:@" "];
        if (nl.location == NSNotFound || sp.location == NSNotFound || sp.location > nl.location) continue;
        if (![[reply substringToIndex:sp.location] isEqual:ident]) continue;
        *status = [[reply substringWithRange:NSMakeRange(sp.location + 1, nl.location - sp.location - 1)] intValue];
        return [[NSData alloc] initWithBase64EncodedString:[reply substringFromIndex:nl.location + 1] options:NSDataBase64DecodingIgnoreUnknownCharacters] ?: [NSData data];
    }
    qemu_ios_agent_cancel(ident.UTF8String);
    *status = -1002;
    return nil;
}
static NSData *agent_spawn(NSArray<NSString *> *argv, int *status)
{
    NSMutableData *b = [NSMutableData data];
    for (NSString *a in argv) [b appendBytes:a.UTF8String length:strlen(a.UTF8String) + 1];
    return agent_call(@"spawn", nil, b, status);
}
/* A file into iOS 6 in pieces: the agent takes requests of up to 256 KiB, and base64 makes a piece a third bigger. */
static int agent_put(NSString *gp, NSData *d, NSString *mode)
{
    const NSUInteger chunk = 96 << 10;
    NSUInteger off = 0;
    int st = 0;
    do {
        NSUInteger n = MIN(chunk, d.length - off);
        agent_call(@"putpart", [NSString stringWithFormat:@"%lu %d %@ %@", (unsigned long)off, off + n >= d.length ? 1 : 0, mode, gp],
                   [d subdataWithRange:NSMakeRange(off, n)], &st);
        off += n;
    } while (st == 0 && off < d.length);
    return st;
}
static void slog(NSString *s) { fprintf(stderr, "[shared] %s\n", s.UTF8String); }

/* Two-way sync of Documents/Shared with /var/mobile/Media/Hexarium. The newer change wins; deletions stay put. */
static NSString *sig(unsigned long long size, double mtime) { return [NSString stringWithFormat:@"%llu:%lld", size, (long long)mtime]; }
static void shared_sync(void)
{
    static bool ready, noFind;
    int st;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *host = docs(@"Shared"), *statePath = docs(@".shared-state.plist");
    [fm createDirectoryAtPath:host withIntermediateDirectories:YES attributes:nil error:nil];
    if (!ready) {
        agent_spawn(@[ @"/bin/mkdir", @"-p", guest_shared ], &st);
        if (st != 0) return;
        agent_call(@"chown", [@"501 501 " stringByAppendingString:guest_shared], nil, &st);
        ready = true;
        slog(@"guest folder ready");
    }
    /* What iOS 6 holds */
    NSMutableDictionary *G = [NSMutableDictionary dictionary];
    if (!noFind) {
        NSData *out = agent_spawn(@[ @"/usr/bin/find", guest_shared, @"-type", @"f", @"-printf", @"%s %T@ %P\n" ], &st);
        if (st != 0) { noFind = true; slog([NSString stringWithFormat:@"no GNU find in iOS 6 (%d): only iPhone -> iOS 6", st]); }
        else for (NSString *l in [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"]) {
            NSArray *p = [l componentsSeparatedByString:@" "];
            if (p.count < 3) continue;
            NSString *rel = [[p subarrayWithRange:NSMakeRange(2, p.count - 2)] componentsJoinedByString:@" "];
            G[rel] = sig([p[0] longLongValue], [p[1] doubleValue]);
        }
    }
    /* What this phone holds */
    NSMutableDictionary *H = [NSMutableDictionary dictionary];
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:host];
    for (NSString *rel in en) {
        NSDictionary *a = en.fileAttributes;
        if (![a.fileType isEqual:NSFileTypeRegular] || [rel.lastPathComponent hasPrefix:@"."]) continue;
        H[rel] = sig(a.fileSize, a.fileModificationDate.timeIntervalSince1970);
    }
    NSMutableDictionary *S = [[NSDictionary dictionaryWithContentsOfFile:statePath] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableSet *all = [NSMutableSet setWithArray:H.allKeys];
    [all addObjectsFromArray:G.allKeys];
    bool changed = false;
    for (NSString *rel in all) {
        NSString *hs = H[rel], *gs = G[rel];
        NSMutableDictionary *rec = [S[rel] mutableCopy] ?: [NSMutableDictionary dictionary];
        bool hostNew = hs && ![rec[@"h"] isEqual:hs];
        bool guestNew = gs && ![rec[@"g"] isEqual:gs] && ![rec[@"g"] isEqual:@"?"];
        if ([rec[@"g"] isEqual:@"?"] && gs) { rec[@"g"] = gs; S[rel] = rec; changed = true; }
        if (hostNew && (!guestNew || [hs componentsSeparatedByString:@":"][1].longLongValue >= [gs componentsSeparatedByString:@":"][1].longLongValue)) {
            NSString *gp = [guest_shared stringByAppendingPathComponent:rel];
            NSData *d = [NSData dataWithContentsOfFile:[host stringByAppendingPathComponent:rel] options:NSDataReadingMappedIfSafe error:nil];
            if (!d) continue;
            agent_spawn(@[ @"/bin/mkdir", @"-p", gp.stringByDeletingLastPathComponent ], &st);
            st = agent_put(gp, d, @"0644");
            if (st != 0) { slog([NSString stringWithFormat:@"put %@ failed: %d", rel, st]); continue; }
            agent_call(@"chown", [@"501 501 " stringByAppendingString:gp], nil, &st);
            rec[@"h"] = hs; rec[@"g"] = @"?"; S[rel] = rec; changed = true;
            slog([@"-> iOS 6: " stringByAppendingString:rel]);
        } else if (guestNew) {
            NSString *gp = [guest_shared stringByAppendingPathComponent:rel], *hp = [host stringByAppendingPathComponent:rel];
            unsigned long long size = [[gs componentsSeparatedByString:@":"][0] longLongValue];
            NSMutableData *d = [NSMutableData data];
            const unsigned long long chunk = 512 << 10;
            st = 0;
            while (st == 0 && d.length < size) {
                NSData *part = agent_call(@"getrange", [NSString stringWithFormat:@"%lu %llu %@", (unsigned long)d.length, MIN(chunk, size - d.length), gp], nil, &st);
                if (st != 0 || !part.length) break;
                [d appendData:part];
            }
            if (st != 0 || d.length != size) { slog([NSString stringWithFormat:@"get %@ failed: %d", rel, st]); continue; }
            [fm createDirectoryAtPath:hp.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            if (![d writeToFile:hp atomically:YES]) continue;
            double mt = [[gs componentsSeparatedByString:@":"][1] doubleValue];
            [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:mt] } ofItemAtPath:hp error:nil];
            rec[@"h"] = sig(size, mt); rec[@"g"] = gs; S[rel] = rec; changed = true;
            slog([@"<- iOS 6: " stringByAppendingString:rel]);
        }
    }
    if (changed) [S writeToFile:statePath atomically:YES];
}

/* ------------------------------------------------------------------ installer */

/* The entries of a zip (an .ipa), read here so iOS 6 needs no unzip of its own. */
static uint32_t le32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static uint16_t le16(const uint8_t *p) { return p[0] | p[1] << 8; }
typedef struct { NSString *name; uint32_t method, csize, usize, local, attr; } ZipEntry;
static NSArray<NSValue *> *zip_list(NSData *z, NSMutableArray<NSString *> *names)
{
    const uint8_t *b = z.bytes;
    size_t n = z.length;
    if (n < 22) return nil;
    size_t e = n - 22, stop = n > 65557 ? n - 65557 : 0;
    while (le32(b + e) != 0x06054b50) { if (e == stop) return nil; e--; }
    size_t off = le32(b + e + 16), count = le16(b + e + 10);
    NSMutableArray *out = [NSMutableArray array];
    for (size_t i = 0; i < count; i++) {
        if (off + 46 > n || le32(b + off) != 0x02014b50) return nil;
        size_t nl = le16(b + off + 28), el = le16(b + off + 30), cl = le16(b + off + 32);
        if (off + 46 + nl > n) return nil;
        ZipEntry z = { nil, le16(b + off + 10), le32(b + off + 20), le32(b + off + 24), le32(b + off + 42), le32(b + off + 38) };
        NSString *name = [[NSString alloc] initWithBytes:b + off + 46 length:nl encoding:NSUTF8StringEncoding] ?: @"";
        [names addObject:name];
        [out addObject:[NSValue valueWithBytes:&z objCType:@encode(ZipEntry)]];
        off += 46 + nl + el + cl;
    }
    return out;
}
static NSData *zip_read(NSData *z, ZipEntry e)
{
    const uint8_t *b = z.bytes;
    if ((size_t)e.local + 30 > z.length || le32(b + e.local) != 0x04034b50) return nil;
    size_t data = e.local + 30 + le16(b + e.local + 26) + le16(b + e.local + 28);
    if (data + e.csize > z.length) return nil;
    if (e.method == 0) return [z subdataWithRange:NSMakeRange(data, e.csize)];
    if (e.method != 8) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:e.usize];
    z_stream s = {0};
    if (inflateInit2(&s, -MAX_WBITS) != Z_OK) return nil;
    s.next_in = (Bytef *)b + data; s.avail_in = e.csize;
    s.next_out = out.mutableBytes; s.avail_out = e.usize;
    int r = inflate(&s, Z_FINISH);
    inflateEnd(&s);
    return (r == Z_STREAM_END && s.total_out == e.usize) ? out : nil;
}
static NSString *spawn_text(NSData *d) { return [[NSString alloc] initWithData:d ?: [NSData data] encoding:NSUTF8StringEncoding] ?: @""; }
static NSString *agent_error(int st)
{
    if (st == -1000) return L(@"iOS 6 isn't answering yet: wait for the Home Screen.", @"iOS 6 ещё не отвечает: дождись рабочего стола.");
    if (st == -1002) return L(@"iOS 6 took too long to answer.", @"iOS 6 слишком долго не отвечала.");
    return [NSString stringWithFormat:L(@"Error %d.", @"Ошибка %d."), st];
}
/* Puts an .ipa's app in /Applications and has SpringBoard pick it up. Runs on agent_queue. */
static NSString *install_ipa(NSData *z, void (^progress)(NSString *), bool *ok)
{
    *ok = false;
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSArray<NSValue *> *entries = zip_list(z, names);
    if (!entries) return L(@"This isn't an IPA (no zip inside).", @"Это не IPA (внутри не zip).");
    NSString *app = nil;
    for (NSString *n in names) {
        NSArray *c = n.pathComponents;
        if (c.count >= 2 && [c[0] isEqual:@"Payload"] && [c[1] hasSuffix:@".app"]) { app = c[1]; break; }
    }
    if (!app) return L(@"There is no Payload/….app in this IPA.", @"В этом IPA нет Payload/….app.");
    NSString *prefix = [NSString stringWithFormat:@"Payload/%@/", app], *dest = [@"/Applications" stringByAppendingPathComponent:app];
    NSString *exe = nil, *title = app.stringByDeletingPathExtension;
    NSUInteger ip = [names indexOfObject:[prefix stringByAppendingString:@"Info.plist"]];
    if (ip != NSNotFound) {
        ZipEntry e; [entries[ip] getValue:&e];
        NSData *d = zip_read(z, e);
        NSDictionary *info = d ? [NSPropertyListSerialization propertyListWithData:d options:0 format:nil error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class]) {
            exe = info[@"CFBundleExecutable"];
            title = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: title;
        }
    }
    NSMutableOrderedSet *dirs = [NSMutableOrderedSet orderedSetWithObject:dest];
    NSMutableArray<NSNumber *> *files = [NSMutableArray array];
    for (NSUInteger i = 0; i < names.count; i++) {
        if (![names[i] hasPrefix:prefix]) continue;
        NSString *rel = [names[i] substringFromIndex:prefix.length];
        if ([rel containsString:@".."]) continue;
        if ([names[i] hasSuffix:@"/"]) { if (rel.length) [dirs addObject:[dest stringByAppendingPathComponent:rel]]; continue; }
        [dirs addObject:[dest stringByAppendingPathComponent:rel].stringByDeletingLastPathComponent];
        [files addObject:@(i)];
    }
    int st;
    progress(L(@"Preparing…", @"Готовлю…"));
    agent_spawn(@[ @"/bin/rm", @"-rf", dest ], &st);
    if (st != 0) return agent_error(st);
    NSArray *all = dirs.array;
    for (NSUInteger i = 0; i < all.count; i += 200) {
        NSMutableArray *argv = [@[ @"/bin/mkdir", @"-p" ] mutableCopy];
        [argv addObjectsFromArray:[all subarrayWithRange:NSMakeRange(i, MIN(200, all.count - i))]];
        agent_spawn(argv, &st);
        if (st != 0) return agent_error(st);
    }
    NSUInteger done = 0;
    for (NSNumber *i in files) {
        ZipEntry e; [entries[i.unsignedIntegerValue] getValue:&e];
        NSString *rel = [names[i.unsignedIntegerValue] substringFromIndex:prefix.length];
        if (((e.attr >> 16) & 0170000) == 0120000) continue;            /* symlinks: none in iOS 6 apps */
        NSData *d = zip_read(z, e);
        if (!d) return [NSString stringWithFormat:L(@"Couldn't unpack %@.", @"Не удалось распаковать %@."), rel];
        bool x = [rel isEqual:exe] || ((e.attr >> 16) & 0111);
        st = agent_put([dest stringByAppendingPathComponent:rel], d, x ? @"0755" : @"0644");
        if (st != 0) return agent_error(st);
        progress([NSString stringWithFormat:L(@"Copying %lu of %lu", @"Копирую %lu из %lu"), (unsigned long)++done, (unsigned long)files.count]);
    }
    progress(L(@"Adding it to the Home Screen…", @"Добавляю на рабочий стол…"));
    agent_spawn(@[ @"/usr/bin/uicache" ], &st);
    *ok = true;
    if (st != 0) return [NSString stringWithFormat:L(@"%@ is installed. iOS 6 has no uicache, so restart SpringBoard (hold power and turn iPhone 4 off and on) to see it.", @"%@ установлено. В iOS 6 нет uicache, поэтому перезапусти iPhone 4 (удерживать питание), чтобы оно появилось."), title];
    return [NSString stringWithFormat:L(@"%@ is on the Home Screen.", @"%@ теперь на рабочем столе."), title];
}
static NSString *install_deb(NSData *d, void (^progress)(NSString *), bool *ok)
{
    *ok = false;
    if (d.length < 8 || memcmp(d.bytes, "!<arch>\n", 8)) return L(@"This isn't a .deb package.", @"Это не пакет .deb.");
    int st;
    NSString *gp = @"/var/tmp/hexarium-install.deb";
    progress(L(@"Copying…", @"Копирую…"));
    st = agent_put(gp, d, @"0644");
    if (st != 0) return agent_error(st);
    progress(L(@"Installing (dpkg)…", @"Устанавливаю (dpkg)…"));
    NSData *out = agent_spawn(@[ @"/usr/bin/dpkg", @"-i", gp ], &st);
    NSString *text = [spawn_text(out) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length > 1500) text = [@"…" stringByAppendingString:[text substringFromIndex:text.length - 1500]];
    agent_call(@"unlink", gp, nil, &(int){0});
    if (st == 127 || st == -2) return L(@"There is no dpkg in iOS 6: install Cydia first.", @"В iOS 6 нет dpkg: сначала нужна Cydia.");
    if (st != 0) return [NSString stringWithFormat:@"%@\n\n%@", agent_error(st), text];
    agent_spawn(@[ @"/usr/bin/uicache" ], &st);
    *ok = true;
    return [NSString stringWithFormat:L(@"Installed. Tweaks start working after a respring.\n\n%@", @"Установлено. Твики заработают после перезапуска SpringBoard.\n\n%@"), text];
}

@interface Installer : NSObject <UIDocumentPickerDelegate>
@property (weak) UIViewController *host;
@end
@implementation Installer
+ (instancetype)shared { static Installer *i; if (!i) i = [Installer new]; return i; }
- (void)pickFrom:(UIViewController *)vc
{
    self.host = vc;
    if (!agent_queue || qemu_ios_agent_status() != 1) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:L(@"Start iPhone 4 first", @"Сначала запусти iPhone 4")
            message:L(@"Apps are installed into a running iOS 6: wait for the Home Screen, then try again.", @"Приложения ставятся в работающую iOS 6: дождись рабочего стола и попробуй снова.") preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [vc presentViewController:a animated:YES completion:nil];
        return;
    }
    NSMutableArray *types = [NSMutableArray array];
    for (NSString *ext in @[ @"ipa", @"deb" ]) { UTType *u = [UTType typeWithFilenameExtension:ext]; if (u) [types addObject:u]; }
    [types addObject:UTTypeData];
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    p.delegate = self;
    [vc presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *u = urls.firstObject;
    NSString *ext = u.pathExtension.lowercaseString;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:u.lastPathComponent message:L(@"Starting…", @"Начинаю…") preferredStyle:UIAlertControllerStyleAlert];
    UIViewController *top = self.host;
    while (top.presentedViewController) top = top.presentedViewController;
    [top presentViewController:a animated:YES completion:nil];
    void (^progress)(NSString *) = ^(NSString *s) { dispatch_async(dispatch_get_main_queue(), ^{ a.message = s; }); };
    dispatch_async(agent_queue, ^{
        NSData *d = [NSData dataWithContentsOfURL:u options:NSDataReadingMappedIfSafe error:nil];
        bool ok = false;
        NSString *msg = !d ? L(@"Couldn't read the file.", @"Не удалось прочитать файл.")
            : [ext isEqual:@"deb"] ? install_deb(d, progress, &ok) : install_ipa(d, progress, &ok);
        [NSFileManager.defaultManager removeItemAtURL:u error:nil];
        fprintf(stderr, "[install] %s: %s\n", u.lastPathComponent.UTF8String, msg.UTF8String);
        dispatch_async(dispatch_get_main_queue(), ^{
            a.title = ok ? L(@"Done", @"Готово") : L(@"Not installed", @"Не установлено");
            a.message = msg;
            [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            if (ok && [ext isEqual:@"deb"])
                [a addAction:[UIAlertAction actionWithTitle:L(@"Respring", @"Перезапустить SpringBoard") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                    dispatch_async(agent_queue, ^{ int st; agent_spawn(@[ @"/bin/launchctl", @"stop", @"com.apple.SpringBoard" ], &st); });
                }]];
        });
    });
}
@end

/* ------------------------------------------------------------- Hexarium Tools */

/* What a fresh iOS 6 lacks today, put in with one tap, like VMware Tools: current root certificates (so Cydia and
 * websites trust modern HTTPS) through Chestnut's ittrust, and this iPhone's time zone. Runs on agent_queue. */
static NSString *tools_flag(void) { return [docs(@"State") stringByAppendingPathComponent:@".tools"]; }
static bool tools_installed(void) { return [NSFileManager.defaultManager fileExistsAtPath:tools_flag()]; }
static NSString *tools_install(void (^progress)(NSString *), bool *ok)
{
    *ok = false;
    NSString *g = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Guest"];
    NSData *helper = [NSData dataWithContentsOfFile:[g stringByAppendingPathComponent:@"ittrust"]];
    NSArray *certs = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:[g stringByAppendingPathComponent:@"certs"] error:nil]
                      sortedArrayUsingSelector:@selector(compare:)];
    if (!helper || !certs.count) return L(@"This build carries no Tools.", @"В этой сборке нет Tools.");
    int st;
    NSString *tool = @"/var/tmp/hexarium-ittrust", *cer = @"/var/tmp/hexarium-root.der";
    progress(L(@"Preparing…", @"Готовлю…"));
    st = agent_put(tool, helper, @"0755");
    if (st != 0) return agent_error(st);
    NSUInteger added = 0, i = 0;
    for (NSString *c in certs) {
        progress([NSString stringWithFormat:L(@"Root certificates: %lu of %lu", @"Корневые сертификаты: %lu из %lu"), (unsigned long)++i, (unsigned long)certs.count]);
        NSData *d = [NSData dataWithContentsOfFile:[[g stringByAppendingPathComponent:@"certs"] stringByAppendingPathComponent:c]];
        if (!d || agent_put(cer, d, @"0644") != 0) continue;
        agent_spawn(@[ tool, @"add", cer ], &st);
        if (st == 0) added++;
        else if (st == -1000 || st == -1002) return agent_error(st);
    }
    agent_call(@"unlink", cer, nil, &st);
    agent_call(@"unlink", tool, nil, &st);
    progress(L(@"Time zone…", @"Часовой пояс…"));
    NSString *tz = NSTimeZone.localTimeZone.name;
    bool zone = false;
    if ([tz rangeOfString:@".."].location == NSNotFound && tz.length) {
        agent_spawn(@[ @"/bin/ln", @"-sf", [@"/usr/share/zoneinfo/" stringByAppendingString:tz], @"/var/db/timezone/localtime" ], &st);
        zone = st == 0;
    }
    fprintf(stderr, "[tools] %lu of %lu root certificates, time zone %s: %s\n", (unsigned long)added, (unsigned long)certs.count, tz.UTF8String, zone ? "set" : "not set");
    if (!added) return L(@"iOS 6 took none of the certificates.", @"iOS 6 не приняла ни одного сертификата.");
    *ok = true;
    [@"" writeToFile:tools_flag() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return [NSString stringWithFormat:L(@"%lu root certificates added%@. Restart SpringBoard to see the time zone.", @"Добавлено корневых сертификатов: %lu%@. Перезапусти SpringBoard, чтобы применился часовой пояс."),
            (unsigned long)added, zone ? [NSString stringWithFormat:L(@", time zone %@", @", часовой пояс %@"), tz] : @""];
}

/* Started once iPhone 4 runs: the shared folder every few seconds, iOS 6's copies to this phone's pasteboard. */
static void services_start(void)
{
    agent_queue = dispatch_queue_create("hexarium.agent", DISPATCH_QUEUE_SERIAL);
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, agent_queue);
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(t, ^{ @autoreleasepool { if (qemu_ios_ui_ready()) shared_sync(); } });
    dispatch_resume(t);
    static dispatch_source_t keep; keep = t;
    static uint64_t pb;
    [NSTimer scheduledTimerWithTimeInterval:.7 repeats:YES block:^(NSTimer *x) {
        if (!qemu_ios_ui_ready()) return;
        char *text = qemu_ios_ui_guest_pasteboard(&pb);
        if (!text) return;
        UIPasteboard.generalPasteboard.string = [NSString stringWithUTF8String:text] ?: @"";
        free(text);
    }];
}

/* -------------------------------------------------------------------- screen */

@interface ScreenView : UIView {
@public
    IOSurfaceRef _surf[3];
}
@property uint64_t serial;
@property int sw, sh, cur;
/* Fingers, by the id the guest knows them under. Moves wait for the next frame (one per frame is all the
 * guest can use); a press or release goes at once, with the moves of the other fingers. A release the
 * engine could not take is kept and sent again, so a finger can never stay down in iOS 6. */
@property NSMapTable<UITouch *, NSNumber *> *ids;
@property NSMutableDictionary<NSNumber *, NSValue *> *moves;
@property NSMutableArray<NSData *> *retry;
@property uint32_t nextId;
@property uint64_t inputId, lastStamp;
@end
@implementation ScreenView
- (instancetype)initWithFrame:(CGRect)f
{
    if ((self = [super initWithFrame:f])) {
        self.multipleTouchEnabled = YES;
        self.ids = [NSMapTable strongToStrongObjectsMapTable];
        self.moves = [NSMutableDictionary dictionary];
        self.retry = [NSMutableArray array];
    }
    return self;
}
- (QemuIosPortableContact)contact:(uint32_t)i phase:(uint32_t)ph at:(CGPoint)p
{
    QemuIosPortableContact c = {sizeof(c), 1, i, ph,
        MIN(MAX(p.x / self.bounds.size.width, 0), 1), MIN(MAX(p.y / self.bounds.size.height, 0), 1)};
    return c;
}
- (bool)send:(NSData *)batch
{
    if (!qemu_ios_ui_ready()) return true;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (now <= self.lastStamp) now = self.lastStamp + 1;
    self.lastStamp = now;
    int r = qemu_ios_portable_touch(++_inputId, now, batch.bytes, batch.length / sizeof(QemuIosPortableContact));
    return r == QEMU_IOS_QUEUED || r == QEMU_IOS_OK;
}
/* Sends the waiting moves plus `extra` (presses and releases) as one batch. */
- (void)flushWith:(NSData *)extra
{
    NSMutableData *b = [NSMutableData data];
    NSMutableSet *inExtra = [NSMutableSet set];
    const QemuIosPortableContact *e = extra.bytes;
    for (size_t i = 0; i < extra.length / sizeof(*e); i++) [inExtra addObject:@(e[i].contact_id)];
    for (NSNumber *k in self.moves) {
        if ([inExtra containsObject:k]) continue;
        QemuIosPortableContact c = [self contact:k.unsignedIntValue phase:QEMU_IOS_TOUCH_UPDATE at:self.moves[k].CGPointValue];
        [b appendBytes:&c length:sizeof(c)];
    }
    [self.moves removeAllObjects];
    if (extra) [b appendData:extra];
    if (!b.length) return;
    if (![self send:b] && extra) [self.retry addObject:extra];
}
- (void)flushMove
{
    NSArray *again = [self.retry copy];
    [self.retry removeAllObjects];
    for (NSData *d in again) if (![self send:d]) [self.retry addObject:d];
    [self flushWith:nil];
}
- (void)touchesBegan:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e
{
    NSMutableData *b = [NSMutableData data];
    for (UITouch *t in ts) {
        if ([self.ids objectForKey:t] || self.ids.count >= 5) continue;
        uint32_t i = ++_nextId;
        [self.ids setObject:@(i) forKey:t];
        QemuIosPortableContact c = [self contact:i phase:QEMU_IOS_TOUCH_BEGIN at:[t locationInView:self]];
        [b appendBytes:&c length:sizeof(c)];
    }
    if (b.length) [self flushWith:b];
}
- (void)touchesMoved:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e
{
    for (UITouch *t in ts) {
        NSNumber *i = [self.ids objectForKey:t];
        if (i) self.moves[i] = [NSValue valueWithCGPoint:[t locationInView:self]];
    }
}
- (void)finish:(NSSet<UITouch *> *)ts phase:(uint32_t)ph
{
    NSMutableData *b = [NSMutableData data];
    for (UITouch *t in ts) {
        NSNumber *i = [self.ids objectForKey:t];
        if (!i) continue;
        [self.ids removeObjectForKey:t];
        QemuIosPortableContact c = [self contact:i.unsignedIntValue phase:ph at:[t locationInView:self]];
        [b appendBytes:&c length:sizeof(c)];
    }
    if (b.length) [self flushWith:b];
}
- (void)touchesEnded:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e { [self finish:ts phase:QEMU_IOS_TOUCH_END]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e { [self finish:ts phase:QEMU_IOS_TOUCH_END]; }
- (void)tick
{
    [self flushMove];
    const void *px = NULL;
    int w = 0, h = 0;
    uint64_t s = self.serial;
    if (!qemu_ios_ui_frame(&px, &w, &h, &s) || !px || w <= 0 || h <= 0) return;
    self.serial = s;
    /* Straight into one of three surfaces the compositor reads as they are: no image to build and upload. */
    if (w != self.sw || h != self.sh) {
        for (int k = 0; k < 3; k++) if (_surf[k]) CFRelease(_surf[k]);
        for (int k = 0; k < 3; k++) _surf[k] = IOSurfaceCreate((__bridge CFDictionaryRef)@{ (id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h),
            (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA') });
        self.sw = w; self.sh = h;
    }
    IOSurfaceRef sf = _surf[self.cur = (self.cur + 1) % 3];
    if (!sf) return;
    IOSurfaceLock(sf, 0, NULL);
    uint8_t *dst = IOSurfaceGetBaseAddress(sf);
    size_t stride = IOSurfaceGetBytesPerRow(sf), row = (size_t)w * 4;
    if (stride == row) memcpy(dst, px, row * h);
    else for (int y = 0; y < h; y++) memcpy(dst + y * stride, (const uint8_t *)px + y * row, row);
    IOSurfaceUnlock(sf, 0, NULL);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.contents = (__bridge id)sf;
    [CATransaction commit];
}
@end

/* -------------------------------------------------------------------- sound */

/* iOS 6's sound: the engine's mixer, 44.1 kHz stereo 16-bit, read here and played through a ring of 2 s. */
extern uint64_t qemu_ios_audio_capture_start(void);
extern int qemu_ios_audio_capture_read(uint64_t generation, void *buffer, int capacity, double *seconds);
extern void qemu_ios_audio_capture_stop(uint64_t generation);
#define SND_RING 88200
#define SND_PRIME 2646      /* 60 ms before playing starts again */
#define SND_MAX 11025       /* 250 ms queued at most: later packets are dropped, so the sound never lags */
static int16_t snd_ring[SND_RING * 2];
static _Atomic uint64_t snd_w, snd_r;
static AVAudioEngine *snd_engine;
static _Atomic bool snd_enabled = true;    /* the Settings switch, read by the render thread */
static bool snd_on(void)
{
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    return [d objectForKey:@"sound"] ? [d boolForKey:@"sound"] : true;
}
static void sound_start(void)
{
    atomic_store(&snd_enabled, snd_on());
    if (snd_engine) return;
    AVAudioSession *s = AVAudioSession.sharedInstance;
    [s setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    [s setActive:YES error:nil];
    AVAudioFormat *f = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
    __block bool primed = false;
    AVAudioSourceNode *src = [[AVAudioSourceNode alloc] initWithFormat:f renderBlock:^OSStatus(BOOL *silence, const AudioTimeStamp *ts, AVAudioFrameCount n, AudioBufferList *out) {
        float *L = out->mBuffers[0].mData, *R = out->mNumberBuffers > 1 ? out->mBuffers[1].mData : NULL;
        uint64_t r = atomic_load(&snd_r), w = atomic_load(&snd_w);
        if (!primed && w - r >= SND_PRIME) primed = true;
        for (AVAudioFrameCount i = 0; i < n; i++) {
            if (primed && r < w && atomic_load(&snd_enabled)) {
                size_t k = (r % SND_RING) * 2;
                L[i] = snd_ring[k] / 32768.f;
                if (R) R[i] = snd_ring[k + 1] / 32768.f;
                r++;
            } else {
                L[i] = 0; if (R) R[i] = 0;
                if (r >= w) primed = false;
                else if (!atomic_load(&snd_enabled)) r++;
            }
        }
        atomic_store(&snd_r, r);
        return noErr;
    }];
    snd_engine = [AVAudioEngine new];
    [snd_engine attachNode:src];
    [snd_engine connect:src to:snd_engine.mainMixerNode format:f];
    NSError *e = nil;
    if (![snd_engine startAndReturnError:&e]) fprintf(stderr, "[sound] no output: %s\n", e.localizedDescription.UTF8String);
    [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil usingBlock:^(NSNotification *x) {
        if ([x.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeEnded) {
            [AVAudioSession.sharedInstance setActive:YES error:nil];
            [snd_engine startAndReturnError:nil];
        }
    }];
    [NSThread detachNewThreadWithBlock:^{
        static int16_t buf[8192];
        uint64_t g = 0;
        for (;;) {
            if (!qemu_ios_ui_ready()) { usleep(200000); continue; }
            if (!g && !(g = qemu_ios_audio_capture_start())) { usleep(200000); continue; }
            double sec = 0;
            int bytes = qemu_ios_audio_capture_read(g, buf, sizeof buf, &sec);
            if (bytes < 0) { qemu_ios_audio_capture_stop(g); g = 0; continue; }
            if (bytes == 0) { usleep(5000); continue; }
            uint64_t w = atomic_load(&snd_w), r = atomic_load(&snd_r), frames = (uint64_t)bytes / 4;
            if (w - r + frames > SND_MAX) continue;
            for (uint64_t i = 0; i < frames; i++) {
                size_t k = ((w + i) % SND_RING) * 2;
                snd_ring[k] = buf[i * 2];
                snd_ring[k + 1] = buf[i * 2 + 1];
            }
            atomic_store(&snd_w, w + frames);
        }
    }];
    fprintf(stderr, "[sound] started\n");
}

/* ---------------------------------------------------------------- save state */

/* Quick start: the whole running iPhone 4 to State/state.bin, taken back on the next start instead of a boot. */
/* qemu_ios_state_save, _load and _resume: qemu-ios-ui.h. */
static NSString *state_path(void) { return [docs(@"State") stringByAppendingPathComponent:@"state.bin"]; }
static int state_write(void *f, const void *b, size_t n) { return fwrite(b, 1, n, f) == n ? 0 : -EIO; }
static long state_read(void *f, void *b, size_t n) { size_t r = fread(b, 1, n, f); return r ? (long)r : (ferror(f) ? -EIO : 0); }
/* Blocking: call off the main thread. */
static NSString *state_save(void)
{
    NSString *part = [state_path() stringByAppendingString:@".part"];
    FILE *f = fopen(part.fileSystemRepresentation, "wb");
    if (!f) return L(@"Can't write the file.", @"Не получается записать файл.");
    char err[256] = "";
    int r = qemu_ios_state_save(state_write, f, err, sizeof err);
    if (fclose(f) != 0 && !r) r = -EIO;
    if (r || rename(part.fileSystemRepresentation, state_path().fileSystemRepresentation)) {
        unlink(part.fileSystemRepresentation);
        qemu_ios_state_resume(false);
        return [NSString stringWithFormat:@"%s (%d)", err, r];
    }
    return nil;
}
/* Runs once the machine (started with -S) exists. The file goes either way: the storage moves on from here. */
static NSString *state_load(void)
{
    for (int i = 0; i < 600 && !qemu_ios_ui_ready(); i++) usleep(100000);
    FILE *f = fopen(state_path().fileSystemRepresentation, "rb");
    if (!f) return L(@"The saved state is gone.", @"Сохранённое состояние пропало.");
    char err[256] = "";
    int r = qemu_ios_state_load(state_read, f, err, sizeof err);
    fclose(f);
    unlink(state_path().fileSystemRepresentation);
    if (r) return [NSString stringWithFormat:@"%s (%d)", err, r];
    qemu_ios_state_resume(true);
    return nil;
}

/* --------------------------------------------------------------- phone view */

static bool frame_on(void)
{
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    return [d objectForKey:@"frame"] ? [d boolForKey:@"frame"] : true;
}

/* The phone's whole display: iPhone 4's screen and, with the frame on, the black glass above and below it
 * (camera, speaker, the Home button). The sides have no frame: the screen keeps the full width. */
@interface PhoneView : UIView
@property ScreenView *screen;
@property UIButton *homeButton;
@property CGRect speaker, camera;
@end
@implementation PhoneView
- (instancetype)initWithFrame:(CGRect)f
{
    if ((self = [super initWithFrame:f])) {
        self.backgroundColor = UIColor.blackColor;
        self.contentMode = UIViewContentModeRedraw;
        self.screen = [ScreenView new];
        self.screen.backgroundColor = UIColor.blackColor;
        [self addSubview:self.screen];
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.accessibilityLabel = L(@"Home", @"Домой");
        b.layer.borderColor = [UIColor colorWithWhite:.32 alpha:1].CGColor;
        b.layer.borderWidth = 1.5;
        b.backgroundColor = [UIColor colorWithWhite:.06 alpha:1];
        UIView *sq = [UIView new];
        sq.userInteractionEnabled = NO;
        sq.layer.borderColor = [UIColor colorWithWhite:.75 alpha:.8].CGColor;
        sq.layer.borderWidth = 1.5;
        sq.tag = 7;
        [b addSubview:sq];
        [b addTarget:self action:@selector(homeDown) forControlEvents:UIControlEventTouchDown];
        [b addTarget:self action:@selector(homeUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        self.homeButton = b;
        [self addSubview:b];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(setNeedsLayout) name:@"HexFrame" object:nil];
    }
    return self;
}
- (void)homeDown
{
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    self.homeButton.backgroundColor = [UIColor colorWithWhite:.16 alpha:1];
    if (qemu_ios_ui_ready()) qemu_ios_ui_button(QEMU_IOS_BUTTON_HOME, true);
}
- (void)homeUp
{
    self.homeButton.backgroundColor = [UIColor colorWithWhite:.06 alpha:1];
    if (qemu_ios_ui_ready()) qemu_ios_ui_button(QEMU_IOS_BUTTON_HOME, false);
}
- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect b = self.bounds;
    bool on = frame_on();
    self.homeButton.hidden = !on;
    if (on) {
        /* The full width; glass above and below gets what height is left, at most iPhone 4's own proportions. */
        CGFloat w = b.size.width, bezel = MIN(.4 * w, (b.size.height - 1.5 * w) / 2);
        if (bezel < .2 * w) { w = b.size.height / 1.9; bezel = .2 * w; }
        CGFloat x = (b.size.width - w) / 2, y = (b.size.height - 1.5 * w) / 2;
        self.screen.frame = CGRectMake(x, y, w, 1.5 * w);
        CGFloat top = y - bezel / 2 + MAX(0, self.safeAreaInsets.top - bezel / 2) / 2;
        self.speaker = CGRectMake(b.size.width / 2 - .09 * w, top - .0075 * w, .18 * w, .015 * w);
        self.camera = CGRectMake(b.size.width / 2 - .19 * w - .0125 * w, top - .0125 * w, .025 * w, .025 * w);
        CGFloat d = MIN(.19 * w, bezel * .72);
        self.homeButton.frame = CGRectMake(b.size.width / 2 - d / 2, CGRectGetMaxY(self.screen.frame) + bezel / 2 - d / 2, d, d);
        self.homeButton.layer.cornerRadius = d / 2;
        UIView *sq = [self.homeButton viewWithTag:7];
        sq.frame = CGRectMake(d * .33, d * .33, d * .34, d * .34);
        sq.layer.cornerRadius = d * .08;
    } else {
        CGRect s = UIEdgeInsetsInsetRect(b, self.safeAreaInsets);
        CGFloat w = MIN(s.size.width, s.size.height / 1.5);
        self.screen.frame = CGRectMake(CGRectGetMidX(s) - w / 2, CGRectGetMidY(s) - .75 * w, w, 1.5 * w);
    }
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)r
{
    if (!frame_on()) return;
    [[UIColor colorWithRed:.05 green:.05 blue:.055 alpha:1] setFill];
    UIRectFill(self.bounds);
    [[UIColor colorWithWhite:.2 alpha:1] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:self.speaker cornerRadius:self.speaker.size.height / 2] fill];
    [[UIColor colorWithRed:.1 green:.11 blue:.14 alpha:1] setFill];
    [[UIBezierPath bezierPathWithOvalInRect:self.camera] fill];
    [[UIColor colorWithWhite:.28 alpha:1] setStroke];
    UIBezierPath *c = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(self.camera, -1, -1)];
    c.lineWidth = 1;
    [c stroke];
}
@end

/* ---------------------------------------------------------------------- logs */

@interface LogController : UIViewController
@end
@implementation LogController
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = L(@"Log", @"Журнал");
    self.view.backgroundColor = ink;
    UITextView *t = [[UITextView alloc] initWithFrame:self.view.bounds];
    t.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    t.editable = NO;
    t.backgroundColor = UIColor.clearColor;
    t.textColor = [UIColor colorWithWhite:.85 alpha:1];
    t.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    t.text = [self report];
    [self.view addSubview:t];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:L(@"Copy", @"Скопировать") style:UIBarButtonItemStylePlain target:self action:@selector(copyLog)];
    if (self.navigationController.viewControllers.firstObject == self)
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];
}
- (NSString *)report
{
    return [NSString stringWithFormat:@"Hexarium %@, iOS %@\n\n== engine\n%@\n\n== iOS 6 console\n%@", [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"],
            UIDevice.currentDevice.systemVersion, tail(docs(@"engine.log"), 12000), tail(docs(@"serial.log"), 20000)];
}
- (void)copyLog { UIPasteboard.generalPasteboard.string = [self report]; self.navigationItem.rightBarButtonItem.title = L(@"Copied", @"Скопировано"); }
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

/* ------------------------------------------------------------------ settings */

static NSString *version(void) { return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]; }
static NSInteger build(void) { return [[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] integerValue]; }
static NSString *const repo = @"https://github.com/loposlops/hexarium";

@class VC;
@interface Settings : UITableViewController
@property (weak) VC *owner;
@end

/* Copies picked files into the shared folder; the sync takes them to iOS 6 within seconds. */
@interface SharedIn : NSObject <UIDocumentPickerDelegate>
@end
@implementation SharedIn
+ (instancetype)shared { static SharedIn *s; if (!s) s = [SharedIn new]; return s; }
- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *u in urls) {
        NSString *dst = [docs(@"Shared") stringByAppendingPathComponent:u.lastPathComponent];
        [fm removeItemAtPath:dst error:nil];
        [fm moveItemAtURL:u toURL:[NSURL fileURLWithPath:dst] error:nil];
    }
}
@end

#include "prep.inc"

/* ---------------------------------------------------------------------- main */

@interface VC : UIViewController <UIDocumentPickerDelegate>
@property UIStackView *home;
@property UILabel *status, *detail;
@property UIButton *start, *import, *prepare;
@property UIView *phone;
@property CMMotionManager *motion;
@property ScreenView *screen;
@property CADisplayLink *link;
@end

@implementation VC
- (BOOL)prefersStatusBarHidden { return self.phone != nil; }
- (BOOL)prefersHomeIndicatorAutoHidden { return self.phone != nil; }
/* Swipes that start at an edge belong to iOS 6, not to iOS 27. */
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return self.phone ? UIRectEdgeAll : UIRectEdgeNone; }

- (UIButton *)button:(NSString *)title filled:(BOOL)filled action:(SEL)a
{
    UIButtonConfiguration *c = filled ? UIButtonConfiguration.filledButtonConfiguration : UIButtonConfiguration.grayButtonConfiguration;
    c.title = title;
    c.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    c.baseBackgroundColor = filled ? amber : panel;
    c.baseForegroundColor = filled ? UIColor.blackColor : UIColor.whiteColor;
    UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:nil];
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    [b.heightAnchor constraintEqualToConstant:52].active = YES;
    return b;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = ink;
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"Icon60"]];
    icon.layer.cornerRadius = 22;
    icon.clipsToBounds = YES;
    [icon.widthAnchor constraintEqualToConstant:96].active = YES;
    [icon.heightAnchor constraintEqualToConstant:96].active = YES;
    UILabel *title = [UILabel new];
    title.text = @"Hexarium";
    title.font = [UIFont systemFontOfSize:40 weight:UIFontWeightHeavy];
    title.textColor = UIColor.whiteColor;
    self.status = [UILabel new];
    self.status.font = [UIFont systemFontOfSize:19 weight:UIFontWeightSemibold];
    self.status.textColor = UIColor.whiteColor;
    self.detail = [UILabel new];
    self.detail.font = [UIFont systemFontOfSize:16];
    self.detail.textColor = [UIColor colorWithRed:.75 green:.79 blue:.92 alpha:1];
    for (UILabel *l in @[ self.status, self.detail ]) { l.numberOfLines = 0; }
    self.start = [self button:L(@"Start iPhone 4", @"Запустить iPhone 4") filled:YES action:@selector(startPhone)];
    self.import = [self button:L(@"Choose firmware folder", @"Выбрать папку с прошивкой") filled:NO action:@selector(pick)];
    self.prepare = [self button:L(@"Prepare firmware on this iPhone", @"Подготовить прошивку на этом iPhone") filled:NO action:@selector(openPrep)];
    self.home = [[UIStackView alloc] initWithArrangedSubviews:@[ icon, title, self.status, self.detail, self.start, self.import, self.prepare ]];
    self.home.axis = UILayoutConstraintAxisVertical;
    self.home.spacing = 12;
    self.home.alignment = UIStackViewAlignmentLeading;
    [self.home setCustomSpacing:24 afterView:self.detail];
    self.home.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.home];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.home.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:24],
        [self.home.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-24],
        [self.home.centerYAnchor constraintEqualToAnchor:g.centerYAnchor] ]];
    for (UIButton *b in @[ self.start, self.import, self.prepare ]) [b.widthAnchor constraintEqualToAnchor:self.home.widthAnchor].active = YES;
    NSNotificationCenter *n = NSNotificationCenter.defaultCenter;
    /* iOS kills an app that draws in the background, so this must happen before it gets there. */
    [n addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil usingBlock:^(NSNotification *x) { if (self.phone && qemu_ios_ui_ready()) qemu_ios_set_foreground(false); }];
    [n addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *x) {
        if (self.phone && qemu_ios_ui_ready()) qemu_ios_set_foreground(true);
        if (!self.phone && !engine_used) [self refresh];
    }];
    engine_ended = ^(int code) { [self say:L(@"The engine has stopped", @"Движок остановился") detail:[NSString stringWithFormat:L(@"Exit code %d. Reopen the app to start again.", @"Код %d. Чтобы запустить снова, открой приложение заново."), code]]; };
    [self takeJIT];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape.fill"] style:UIBarButtonItemStylePlain target:self action:@selector(openSettings)];
    self.navigationItem.rightBarButtonItem.accessibilityLabel = L(@"Settings", @"Настройки");
    [self refresh];
    if ([NSFileManager.defaultManager fileExistsAtPath:docs(@".running")]) {
        [NSFileManager.defaultManager removeItemAtPath:docs(@".running") error:nil];
        [self say:L(@"The last run was cut short", @"Прошлый запуск прервался") detail:L(@"The log shows where it stopped. Copy it and send it to the developers.", @"В журнале видно, на чём он остановился. Скопируй его и пришли разработчикам.")];
    }
}

/* Right at launch, while StikDebug is certainly awake: later iOS may have put it to sleep. */
- (void)takeJIT
{
    if (!jit_possible()) return;
    jit = JIT_WAITING;
    NSThread *t = [[NSThread alloc] initWithBlock:^{
        int r = hexarium_jit_prepare((size_t)256 << 20);
        dispatch_async(dispatch_get_main_queue(), ^{ jit = r ? JIT_FAILED : JIT_ON; jit_step = r; [self refresh]; });
    }];
    t.qualityOfService = NSQualityOfServiceUserInteractive;
    [t start];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (jit == JIT_WAITING) [self say:L(@"StikDebug does not answer", @"StikDebug не отвечает")
                                  detail:L(@"Close both apps completely and start Hexarium through StikDebug again.", @"Полностью закрой оба приложения и снова запусти Hexarium через StikDebug.")];
    });
}

- (void)say:(NSString *)s detail:(NSString *)d { self.status.text = s; self.detail.text = d; }

- (void)refresh
{
    bool fw = Firmware.root != nil;
    self.start.enabled = fw && jit == JIT_ON && !engine_used;
    NSString *j = jit == JIT_ON ? L(@"JIT: on", @"JIT: включён") : jit == JIT_WAITING ? L(@"JIT: connecting…", @"JIT: подключаю…")
        : jit == JIT_FAILED ? [NSString stringWithFormat:L(@"JIT: failed at step %d", @"JIT: ошибка на шаге %d"), jit_step] : L(@"JIT: off. Start the app through StikDebug (on iOS 26+ with universal.js)", @"JIT: выключен. Запусти приложение через StikDebug (на iOS 26+ со скриптом universal.js)");
    [self say:fw ? L(@"Firmware found", @"Прошивка на месте") : L(@"No firmware yet", @"Прошивки пока нет")
       detail:[j stringByAppendingString:fw ? @"" : L(@"\nPrepare it here, or choose the folder with kboot.bin and nand that Chestnut made on a computer.", @"\nПодготовь её здесь или выбери папку с kboot.bin и nand, которую Chestnut сделал на компьютере.")]];
}

- (void)openPrep
{
    if (![self ready]) return;
    PrepController *p = [PrepController new];
    __weak VC *me = self;
    p.done = ^{ [me refresh]; };
    UINavigationController *n = [[UINavigationController alloc] initWithRootViewController:p];
    n.modalInPresentation = YES;
    [self presentViewController:n animated:YES completion:nil];
}

- (void)showLog
{
    UINavigationController *n = [[UINavigationController alloc] initWithRootViewController:[LogController new]];
    n.view.tintColor = amber;
    [self presentViewController:n animated:YES completion:nil];
}

- (bool)ready
{
    if (jit == JIT_ON) return true;
    [self say:L(@"JIT is off", @"JIT выключен") detail:L(@"Start Hexarium through StikDebug with universal.js, then try again.", @"Запусти Hexarium через StikDebug со скриптом universal.js и попробуй снова.")];
    return false;
}

/* The engine can end the whole app on an error, so leave a note to find on the next launch. */
- (void)begin:(NSArray *)args
{
    [@"" writeToFile:docs(@".running") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    for (UIButton *b in @[ self.start, self.import ]) b.enabled = NO;
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    engine_start(args);
}

- (void)selfTest
{
    if (![self ready]) return;
    [self say:L(@"Testing…", @"Проверяю…") detail:L(@"A small program of ours runs on an emulated processor.", @"На эмулируемом процессоре выполняется наша маленькая программа.")];
    NSString *bin = [NSBundle.mainBundle pathForResource:@"selftest" ofType:@"bin"];
    CFTimeInterval t = CACurrentMediaTime();
    [self begin:@[ @"-M", @"virt", @"-cpu", @"cortex-a15", @"-m", @"64", @"-display", @"none", @"-nic", @"none", @"-monitor", @"none",
                   @"-serial", [@"file:" stringByAppendingString:docs(@"serial.log")],
                   @"-device", [NSString stringWithFormat:@"loader,file=%@,addr=0x41000000,cpu-num=0", esc(bin)] ]];
    [NSTimer scheduledTimerWithTimeInterval:.1 repeats:YES block:^(NSTimer *timer) {
        CFTimeInterval dt = CACurrentMediaTime() - t;
        bool ok = [tail(docs(@"serial.log"), 100) containsString:@"HEXARIUM-OK"];
        if (!ok && dt < 40) return;
        [timer invalidate];
        [NSFileManager.defaultManager removeItemAtPath:docs(@".running") error:nil];
        if (ok) [self say:L(@"✅ The engine works", @"✅ Движок работает")
                   detail:[NSString stringWithFormat:L(@"600 million ARM instructions in %.1f s, start included.\nReopen the app before starting iPhone 4.", @"600 миллионов команд ARM за %.1f с вместе с запуском.\nПеред запуском iPhone 4 открой приложение заново."), dt]];
        else [self say:L(@"❌ No answer from the engine", @"❌ Движок не ответил") detail:L(@"Copy the log and send it to the developers.", @"Скопируй журнал и пришли разработчикам.")];
    }];
}

- (void)startPhone
{
    if (![self ready]) return;
    [self say:L(@"Preparing…", @"Готовлю…") detail:@""];
    self.start.enabled = NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *e = nil;
        NSArray *a = [Firmware arguments:&e];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!a) { self.start.enabled = YES; [self say:L(@"Could not prepare the storage", @"Не получилось подготовить память") detail:e.localizedDescription]; return; }
            bool resume = [NSFileManager.defaultManager fileExistsAtPath:state_path()];
            [self openPhone];
            [self begin:resume ? [a arrayByAddingObject:@"-S"] : a];
            services_start();
            [self offerTools];
            if (resume) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSString *bad = state_load();
                fprintf(stderr, "[state] %s\n", bad ? bad.UTF8String : "continued from the saved state");
                if (bad) dispatch_async(dispatch_get_main_queue(), ^{
                    [self say:L(@"Couldn't continue", @"Не получилось продолжить") detail:[bad stringByAppendingString:L(@"\nReopen the app: iPhone 4 will boot as usual.", @"\nОткрой приложение заново: iPhone 4 загрузится как обычно.")]];
                });
            });
        });
    });
}

/* A press of a guest button: down, then up a moment later (or after `hold` seconds). */
- (void)press:(int)code hold:(double)hold
{
    if (!qemu_ios_ui_ready()) return;
    qemu_ios_ui_button(code, true);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ qemu_ios_ui_button(code, false); });
}

- (UIAction *)act:(NSString *)title symbol:(NSString *)sym run:(void (^)(void))run
{
    return [UIAction actionWithTitle:title image:[UIImage systemImageNamed:sym] identifier:nil handler:^(UIAction *x) { run(); }];
}

/* The floating button, like AssistiveTouch: drag it anywhere, tap it for the panel. */
/* Tilt: the phone's own motion, as iOS 6 expects it: gravity's reaction (upright is +y) in m/s^2 and rotation in
 * rad/s, both in portrait axes. iOS 6 turns its screen by it, which is the landscape mode. */
- (void)startMotion
{
    self.motion = [CMMotionManager new];
    if (!self.motion.deviceMotionAvailable) return;
    self.motion.deviceMotionUpdateInterval = 1.0 / 60;
    NSOperationQueue *q = [NSOperationQueue new];
    q.maxConcurrentOperationCount = 1;
    __block uint32_t fields = QEMU_IOS_MOTION_ACCEL | QEMU_IOS_MOTION_GYRO;
    __block uint64_t last = 0;
    [self.motion startDeviceMotionUpdatesToQueue:q withHandler:^(CMDeviceMotion *m, NSError *e) {
        if (!m || !qemu_ios_ui_ready()) return;
        const double G = 9.80665;
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now <= last) now = last + 1;
        last = now;
        QemuIosPortableMotion s = { sizeof(s), 1, now, fields, 0,
            { -(m.gravity.x + m.userAcceleration.x) * G, -(m.gravity.y + m.userAcceleration.y) * G, -(m.gravity.z + m.userAcceleration.z) * G },
            { m.rotationRate.x, m.rotationRate.y, m.rotationRate.z } };
        if (qemu_ios_portable_motion(&s) == QEMU_IOS_UNSUPPORTED && fields != QEMU_IOS_MOTION_ACCEL) fields = QEMU_IOS_MOTION_ACCEL;
    }];
}

- (void)installTools
{
    if (!agent_queue || qemu_ios_agent_status() != 1) {
        [self say:L(@"iOS 6 isn't ready yet", @"iOS 6 ещё не готова") detail:L(@"Wait for the Home Screen.", @"Дождись рабочего стола.")];
        return;
    }
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Hexarium Tools" message:L(@"Starting…", @"Начинаю…") preferredStyle:UIAlertControllerStyleAlert];
    UIViewController *top = self;
    while (top.presentedViewController) top = top.presentedViewController;
    [top presentViewController:a animated:YES completion:nil];
    dispatch_async(agent_queue, ^{
        bool ok;
        NSString *msg = tools_install(^(NSString *s) { dispatch_async(dispatch_get_main_queue(), ^{ a.message = s; }); }, &ok);
        dispatch_async(dispatch_get_main_queue(), ^{
            a.title = ok ? L(@"Tools installed", @"Tools установлены") : L(@"Not installed", @"Не установлено");
            a.message = msg;
            [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            if (ok) [a addAction:[UIAlertAction actionWithTitle:L(@"Restart SpringBoard", @"Перезапустить SpringBoard") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [self respring]; }]];
        });
    });
}
/* Once per iPhone 4, when its agent first answers: offer the Tools. */
- (void)offerTools
{
    __weak VC *me = self;
    [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *x) {
        if (!me.phone || tools_installed()) { [x invalidate]; return; }
        if (qemu_ios_agent_status() != 1) return;
        [x invalidate];
        UIAlertController *a = [UIAlertController alertControllerWithTitle:L(@"Install Hexarium Tools?", @"Установить Hexarium Tools?")
            message:L(@"Current root certificates (so Cydia and websites work) and this iPhone's time zone.", @"Свежие корневые сертификаты (чтобы работали Cydia и сайты) и часовой пояс этого iPhone.") preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:L(@"Later", @"Позже") style:UIAlertActionStyleCancel handler:^(UIAlertAction *y) {
            [@"" writeToFile:tools_flag() atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }]];
        [a addAction:[UIAlertAction actionWithTitle:L(@"Install", @"Установить") style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) { [me installTools]; }]];
        [me presentViewController:a animated:YES completion:nil];
    }];
}

/* SpringBoard only, not the whole iOS 6: tweaks and new apps take effect, in a few seconds. */
- (void)respring
{
    if (!agent_queue || qemu_ios_agent_status() != 1) {
        [self say:L(@"iOS 6 isn't ready yet", @"iOS 6 ещё не готова") detail:L(@"Wait for the Home Screen.", @"Дождись рабочего стола.")];
        return;
    }
    dispatch_async(agent_queue, ^{ int st; agent_spawn(@[ @"/bin/launchctl", @"stop", @"com.apple.SpringBoard" ], &st); });
}

- (void)turnOff
{
    UIAlertController *a = [UIAlertController alertControllerWithTitle:L(@"Turn off iPhone 4", @"Выключить iPhone 4")
        message:L(@"With a quick start, the next launch continues right where you are, without booting.", @"С быстрым запуском следующий запуск продолжит с этого же места, без загрузки.") preferredStyle:UIAlertControllerStyleActionSheet];
    [a addAction:[UIAlertAction actionWithTitle:L(@"Save and quit (quick start)", @"Сохранить и выйти (быстрый запуск)") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        UIAlertController *w = [UIAlertController alertControllerWithTitle:L(@"Saving…", @"Сохраняю…") message:L(@"Keep the app open.", @"Не закрывай приложение.") preferredStyle:UIAlertControllerStyleAlert];
        [self presentViewController:w animated:YES completion:nil];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *bad = state_save();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (bad) {
                    w.title = L(@"Not saved", @"Не сохранилось");
                    w.message = bad;
                    [w addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                    return;
                }
                w.title = L(@"Saved", @"Сохранено");
                w.message = L(@"Next time iPhone 4 continues from here.", @"В следующий раз iPhone 4 продолжит с этого места.");
                [w addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) { exit(0); }]];
            });
        });
    }]];
    [a addAction:[UIAlertAction actionWithTitle:L(@"Hold power (iOS 6's own turn-off)", @"Удерживать питание (выключение в iOS 6)") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [self press:QEMU_IOS_BUTTON_POWER hold:4]; }]];
    [a addAction:[UIAlertAction actionWithTitle:L(@"Cancel", @"Отмена") style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.sourceView = self.view;
    [self presentViewController:a animated:YES completion:nil];
}

- (void)screenshot
{
    const void *px = NULL;
    int w = 0, h = 0;
    uint64_t s = 0;
    if (!qemu_ios_ui_frame(&px, &w, &h, &s) || !px || w <= 0 || h <= 0) return;
    NSData *copy = [NSData dataWithBytes:px length:(size_t)w * h * 4];
    CGDataProviderRef p = CGDataProviderCreateWithCFData((__bridge CFDataRef)copy);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGImageRef cg = CGImageCreate(w, h, 8, 32, w * 4, cs, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, p, NULL, false, kCGRenderingIntentDefault);
    UIImage *img = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg); CGColorSpaceRelease(cs); CGDataProviderRelease(p);
    UIView *flash = [[UIView alloc] initWithFrame:self.screen.bounds];
    flash.backgroundColor = UIColor.whiteColor;
    [self.screen addSubview:flash];
    [UIView animateWithDuration:.35 animations:^{ flash.alpha = 0; } completion:^(BOOL d) { [flash removeFromSuperview]; }];
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus st) {
        if (st != PHAuthorizationStatusAuthorized && st != PHAuthorizationStatusLimited) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self say:L(@"No access to Photos", @"Нет доступа к «Фото»") detail:L(@"Allow Hexarium to add photos in Settings.", @"Разреши Hexarium добавлять фото в Настройках.")];
            });
            return;
        }
        [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{ [PHAssetChangeRequest creationRequestForAssetFromImage:img]; } completionHandler:nil];
    }];
}

- (void)drag:(UIPanGestureRecognizer *)g
{
    UIView *v = g.view, *p = v.superview;
    CGPoint t = [g translationInView:p];
    UIEdgeInsets in = p.safeAreaInsets;
    CGFloat r = v.bounds.size.width / 2;
    v.center = CGPointMake(MIN(MAX(v.center.x + t.x, in.left + r + 6), p.bounds.size.width - in.right - r - 6),
                           MIN(MAX(v.center.y + t.y, in.top + r + 6), p.bounds.size.height - in.bottom - r - 6));
    [g setTranslation:CGPointZero inView:p];
    if (g.state == UIGestureRecognizerStateEnded) {
        /* Snap to the nearer side, out of the way of the screen. */
        CGFloat x = v.center.x < p.bounds.size.width / 2 ? in.left + r + 6 : p.bounds.size.width - in.right - r - 6;
        [UIView animateWithDuration:.25 animations:^{ v.center = CGPointMake(x, v.center.y); v.alpha = .55; }];
    }
}

- (void)openPhone
{
    [self.navigationController setNavigationBarHidden:YES animated:NO];
    self.home.hidden = YES;
    PhoneView *pv = [[PhoneView alloc] initWithFrame:self.view.bounds];
    pv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.phone = pv;
    [self.view addSubview:self.phone];
    self.screen = pv.screen;
    [self startMotion];
    sound_start();

    UIButton *fab = [UIButton buttonWithType:UIButtonTypeSystem];
    fab.frame = CGRectMake(0, 0, 60, 60);
    fab.layer.cornerRadius = 30;
    fab.backgroundColor = [panel colorWithAlphaComponent:.9];
    fab.layer.borderColor = [amber colorWithAlphaComponent:.6].CGColor;
    fab.layer.borderWidth = 1.5;
    fab.tintColor = amber;
    [fab setImage:[UIImage systemImageNamed:@"hexagon.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    fab.accessibilityLabel = L(@"Controls", @"Управление");
    fab.alpha = .55;
    __weak VC *me = self;
    fab.menu = [UIMenu menuWithTitle:@"iPhone 4" children:@[
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
            [self act:L(@"Home", @"Домой") symbol:@"circle.circle" run:^{ [me press:QEMU_IOS_BUTTON_HOME hold:.12]; }],
            [self act:L(@"Screenshot", @"Снимок экрана") symbol:@"camera.viewfinder" run:^{ [me screenshot]; }],
            [self act:L(@"Power", @"Питание") symbol:@"power" run:^{ [me press:QEMU_IOS_BUTTON_POWER hold:.12]; }],
            [self act:L(@"Restart SpringBoard", @"Перезапустить SpringBoard") symbol:@"arrow.clockwise" run:^{ [me respring]; }],
            [self act:L(@"Turn off…", @"Выключить…") symbol:@"power.circle" run:^{ [me turnOff]; }] ]],
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
            [self act:L(@"Volume up", @"Громче") symbol:@"speaker.plus" run:^{ [me press:QEMU_IOS_BUTTON_VOLUME_UP hold:.12]; }],
            [self act:L(@"Volume down", @"Тише") symbol:@"speaker.minus" run:^{ [me press:QEMU_IOS_BUTTON_VOLUME_DOWN hold:.12]; }] ]],
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
            [self act:L(@"Paste text from iPhone", @"Вставить текст с iPhone") symbol:@"doc.on.clipboard" run:^{
                NSString *t = UIPasteboard.generalPasteboard.string;
                if (t.length && qemu_ios_ui_ready()) qemu_ios_ui_paste(t.UTF8String);
            }],
            [self act:L(@"Install IPA or DEB", @"Установить IPA или DEB") symbol:@"square.and.arrow.down" run:^{ [Installer.shared pickFrom:me]; }],
            [self act:@"Hexarium Tools" symbol:@"wrench.and.screwdriver" run:^{ [me installTools]; }],
            [self act:L(@"Shared folder", @"Общая папка") symbol:@"folder" run:^{ [me openShared]; }],
            [self act:L(@"Log", @"Журнал") symbol:@"doc.text" run:^{ [me showLog]; }],
            [self act:L(@"Settings", @"Настройки") symbol:@"gearshape" run:^{ [me openSettings]; }] ]] ]];
    fab.showsMenuAsPrimaryAction = YES;
    fab.transform = frame_on() ? CGAffineTransformMakeScale(.8, .8) : CGAffineTransformIdentity;
    [fab addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    [self.phone addSubview:fab];
    dispatch_async(dispatch_get_main_queue(), ^{
        UIEdgeInsets in = self.phone.safeAreaInsets;
        fab.center = CGPointMake(self.phone.bounds.size.width - in.right - 36, self.phone.bounds.size.height - in.bottom - 36);
    });

    qemu_ios_ui_attach(NULL, NULL);
    self.link = [CADisplayLink displayLinkWithTarget:self.screen selector:@selector(tick)];
    self.link.preferredFrameRateRange = CAFrameRateRangeMake(30, 60, 60);   /* iPhone 4's screen is 60 Hz: no use waking at 120 */
    [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [self setNeedsStatusBarAppearanceUpdate];
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    [self setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    engine_ended = ^(int code) {
        [NSFileManager.defaultManager removeItemAtPath:docs(@".running") error:nil];
        [self.link invalidate];
        [self.phone removeFromSuperview];
        self.phone = nil;
        self.home.hidden = NO;
        [self.navigationController setNavigationBarHidden:NO animated:NO];
        [self say:L(@"iPhone 4 is off", @"iPhone 4 выключен") detail:L(@"Reopen the app to start it again.", @"Чтобы запустить снова, открой приложение заново.")];
    };
}

- (void)pick
{
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeFolder ]];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *u = urls.firstObject;
    [self say:L(@"Copying the firmware…", @"Копирую прошивку…") detail:L(@"Keep the app open.", @"Не закрывай приложение.")];
    for (UIButton *b in @[ self.start, self.import ]) b.enabled = NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        BOOL scoped = [u startAccessingSecurityScopedResource];
        NSString *src = [Firmware rootIn:u.path depth:2], *part = docs(@"Device.part"), *dst = docs(@"Device");
        NSError *e = nil;
        bool ok = false;
        if (!src) e = [NSError errorWithDomain:@"Hexarium" code:1 userInfo:@{ NSLocalizedDescriptionKey: L(@"There is no kboot.bin and nand in this folder.", @"В этой папке нет kboot.bin и nand.") }];
        else if ([src isEqual:dst]) ok = true;
        else {
            [fm removeItemAtPath:part error:nil];
            if ([fm copyItemAtPath:src toPath:part error:&e]) {
                /* A new firmware starts with clean storage. */
                [fm removeItemAtPath:dst error:nil];
                [fm removeItemAtPath:docs(@"State") error:nil];
                ok = [fm moveItemAtPath:part toPath:dst error:&e];
            } else [fm removeItemAtPath:part error:nil];
        }
        if (scoped) [u stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.import.enabled = YES;
            [self refresh];
            if (!ok) [self say:L(@"Firmware not added", @"Прошивка не добавлена") detail:e.localizedDescription];
        });
    });
}

/* The shared folder from inside the app, since under LiveContainer the Files app can't be pointed at it:
 * files go in through a picker and come out through an export. */
- (void)openShared
{
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:docs(@"Shared") withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray *names = [[fm contentsOfDirectoryAtPath:docs(@"Shared") error:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT SELF BEGINSWITH '.'"]];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:L(@"Shared folder", @"Общая папка")
        message:[NSString stringWithFormat:L(@"In iOS 6: /var/mobile/Media/Hexarium (iFile). Files here now: %lu.", @"В iOS 6: /var/mobile/Media/Hexarium (iFile). Файлов сейчас: %lu."), (unsigned long)names.count]
        preferredStyle:UIAlertControllerStyleActionSheet];
    [a addAction:[UIAlertAction actionWithTitle:L(@"Put files in", @"Положить файлы") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeItem, UTTypeFolder ] asCopy:YES];
        p.allowsMultipleSelection = YES;     /* folders too: they go over whole, subfolders included */
        p.delegate = SharedIn.shared;
        [self presentViewController:p animated:YES completion:nil];
    }]];
    if (names.count)
        [a addAction:[UIAlertAction actionWithTitle:L(@"Take files out", @"Забрать файлы") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            NSMutableArray *urls = [NSMutableArray array];
            for (NSString *n in names) [urls addObject:[NSURL fileURLWithPath:[docs(@"Shared") stringByAppendingPathComponent:n]]];
            UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForExportingURLs:urls asCopy:YES];
            [self presentViewController:p animated:YES completion:nil];
        }]];
    [a addAction:[UIAlertAction actionWithTitle:L(@"Open in Files", @"Открыть в «Файлах»") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:[docs(@"Shared") stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet]]]
                                         options:@{} completionHandler:nil];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:L(@"Cancel", @"Отмена") style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.sourceView = self.view;
    UIViewController *top = self;
    while (top.presentedViewController) top = top.presentedViewController;
    [top presentViewController:a animated:YES completion:nil];
}

- (void)openSettings
{
    Settings *st = [Settings new];
    st.owner = self;
    UINavigationController *n = [[UINavigationController alloc] initWithRootViewController:st];
    n.view.tintColor = amber;
    [self presentViewController:n animated:YES completion:nil];
}

- (void)eraseState
{
    UIAlertController *a = [UIAlertController alertControllerWithTitle:L(@"Erase this iPhone 4?", @"Стереть этот iPhone 4?") message:L(@"Everything done inside iOS 6 will be lost. The firmware stays.", @"Всё, что сделано внутри iOS 6, пропадёт. Прошивка останется.") preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:L(@"Cancel", @"Отмена") style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:L(@"Erase", @"Стереть") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [NSFileManager.defaultManager removeItemAtPath:docs(@"State") error:nil];
        [self refresh];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
@end

@implementation Settings
- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (NSArray<NSArray *> *)rows
{
    /* section title, then rows of { title, detail, selector name or "" } */
    return @[
        @[ @"Hexarium", @[ L(@"Version", @"Версия"), version(), @"" ], @[ L(@"Check for updates", @"Проверить обновления"), @"", @"checkUpdates" ],
           @[ L(@"Project on GitHub", @"Проект на GitHub"), @"", @"openRepo" ] ],
        @[ L(@"Apps", @"Приложения"), @[ L(@"Install IPA or DEB", @"Установить IPA или DEB"), @"", @"install" ], @[ L(@"Install Hexarium Tools", @"Установить Hexarium Tools"), tools_installed() ? L(@"installed", @"установлены") : @"", @"tools" ] ],
        @[ @"iPhone 4", @[ L(@"iPhone frame", @"Рамка iPhone"), frame_on() ? L(@"On", @"Вкл") : L(@"Off", @"Выкл"), @"frame" ], @[ L(@"Sound", @"Звук"), snd_on() ? L(@"On", @"Вкл") : L(@"Off", @"Выкл"), @"sound" ], @[ L(@"Shared folder", @"Общая папка"), @"", @"shared" ], @[ L(@"Erase this iPhone 4", @"Стереть этот iPhone 4"), @"", @"erase" ] ],
        @[ L(@"Diagnostics", @"Диагностика"), @[ L(@"Log", @"Журнал"), @"", @"log" ], @[ L(@"Test the engine", @"Проверить движок"), @"", @"test" ] ],
    ];
}
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = L(@"Settings", @"Настройки");
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
}
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return self.rows.count; }
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s { return self.rows[s][0]; }
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s
{
    if (s == 2) return L(@"The shared folder is Files › Hexarium › Shared here and /var/mobile/Media/Hexarium in iOS 6 (iFile). Erasing returns iPhone 4 to the state the firmware folder was prepared in: everything done inside iOS 6 is lost. The firmware itself stays.",
                         @"Общая папка: здесь «Файлы» › Hexarium › Shared, в iOS 6 – /var/mobile/Media/Hexarium (видно в iFile). Стирание возвращает iPhone 4 в то состояние, в котором была подготовлена папка с прошивкой: всё, что сделано внутри iOS 6, пропадёт. Сама прошивка остаётся.");
    if (s == 1) return L(@"An IPA goes to /Applications, a DEB is installed with dpkg (needs Cydia). iPhone 4 must be running. App Store apps must be decrypted.", @"IPA ставится в /Applications, DEB через dpkg (нужна Cydia). iPhone 4 должен быть запущен. Приложения из App Store должны быть расшифрованы.");
    return nil;
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return (NSInteger)self.rows[s].count - 1; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip
{
    NSArray *r = self.rows[ip.section][ip.row + 1];
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    c.textLabel.text = r[0];
    c.detailTextLabel.text = r[1];
    bool active = [r[2] length] && !(engine_used && ([r[2] isEqual:@"erase"] || [r[2] isEqual:@"test"]));
    c.textLabel.textColor = active ? ([r[2] isEqual:@"erase"] ? UIColor.systemRedColor : self.view.tintColor) : ([r[2] length] ? UIColor.secondaryLabelColor : UIColor.labelColor);
    c.selectionStyle = active ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [t deselectRowAtIndexPath:ip animated:YES];
    NSString *a = self.rows[ip.section][ip.row + 1][2];
    if (!a.length || (engine_used && ([a isEqual:@"erase"] || [a isEqual:@"test"]))) return;
    VC *o = self.owner;
    if ([a isEqual:@"log"]) [self.navigationController pushViewController:[LogController new] animated:YES];
    else if ([a isEqual:@"shared"]) [o performSelector:@selector(openShared)];
    else if ([a isEqual:@"install"]) [Installer.shared pickFrom:self];
    else if ([a isEqual:@"tools"]) [self dismissViewControllerAnimated:YES completion:^{ [o performSelector:@selector(installTools)]; }];
    else if ([a isEqual:@"sound"]) {
        [NSUserDefaults.standardUserDefaults setBool:!snd_on() forKey:@"sound"];
        atomic_store(&snd_enabled, snd_on());
        [t reloadData];
    }
    else if ([a isEqual:@"frame"]) {
        [NSUserDefaults.standardUserDefaults setBool:!frame_on() forKey:@"frame"];
        [NSNotificationCenter.defaultCenter postNotificationName:@"HexFrame" object:nil];
        [t reloadData];
    }
    else if ([a isEqual:@"openRepo"]) [UIApplication.sharedApplication openURL:[NSURL URLWithString:repo] options:@{} completionHandler:nil];
    else if ([a isEqual:@"checkUpdates"]) [self checkUpdates:[t cellForRowAtIndexPath:ip]];
    else if ([a isEqual:@"erase"]) [self dismissViewControllerAnimated:YES completion:^{ [o performSelector:@selector(eraseState)]; }];
    else if ([a isEqual:@"test"]) [self dismissViewControllerAnimated:YES completion:^{ [o performSelector:@selector(selfTest)]; }];
}
- (void)checkUpdates:(UITableViewCell *)cell
{
    cell.detailTextLabel.text = L(@"Checking…", @"Проверяю…");
    NSURL *u = [NSURL URLWithString:@"https://api.github.com/repos/loposlops/hexarium/actions/workflows/hexarium.yml/runs?branch=main&status=success&per_page=1"];
    [[NSURLSession.sharedSession dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        /* Version 0.N: N is the number of successful builds of main, so their count is the newest version. */
        id count = [j isKindOfClass:NSDictionary.class] ? j[@"total_count"] : nil;
        NSInteger theirs = [count isKindOfClass:NSNumber.class] ? [count integerValue] : 0;
        NSString *tag = theirs ? [NSString stringWithFormat:@"v0.%ld", (long)theirs] : nil;
        NSArray *runs = [j isKindOfClass:NSDictionary.class] ? j[@"workflow_runs"] : nil;
        NSString *page = [runs isKindOfClass:NSArray.class] && runs.count && [runs[0][@"html_url"] isKindOfClass:NSString.class] ? runs[0][@"html_url"] : repo;
        dispatch_async(dispatch_get_main_queue(), ^{
            cell.detailTextLabel.text = @"";
            NSString *title, *msg;
            bool newer = theirs > build();
            if (!tag) { title = L(@"Could not check", @"Не получилось проверить"); msg = e.localizedDescription ?: L(@"GitHub did not answer.", @"GitHub не ответил."); }
            else if (newer) { title = [NSString stringWithFormat:L(@"Version %@ is out", @"Вышла версия %@"), [tag substringFromIndex:1]];
                              msg = [NSString stringWithFormat:L(@"You have %@. The new IPA is in the Hexarium archive at the bottom of the build page (sign in to GitHub to download).", @"У тебя %@. Новый IPA в архиве Hexarium внизу страницы сборки (для скачивания нужно войти в GitHub)."), version()]; }
            else { title = L(@"You have the latest version", @"У тебя последняя версия"); msg = version(); }
            UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
            if (newer) [a addAction:[UIAlertAction actionWithTitle:L(@"Open", @"Открыть") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                [UIApplication.sharedApplication openURL:[NSURL URLWithString:page] options:@{} completionHandler:nil]; }]];
            [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:a animated:YES completion:nil];
        });
    }] resume];
}
@end

/* Lets the screen controller decide the status bar, home indicator and edge swipes. */
@interface HexNav : UINavigationController
@end
@implementation HexNav
- (UIViewController *)childViewControllerForStatusBarHidden { return self.topViewController; }
- (UIViewController *)childViewControllerForHomeIndicatorAutoHidden { return self.topViewController; }
- (UIViewController *)childViewControllerForScreenEdgesDeferringSystemGestures { return self.topViewController; }
@end

@interface App : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation App
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o
{
    amber = [UIColor colorWithRed:1 green:.71 blue:.28 alpha:1];
    ink = [UIColor colorWithRed:.04 green:.05 blue:.11 alpha:1];
    panel = [UIColor colorWithRed:.13 green:.16 blue:.31 alpha:1];
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    UINavigationController *nav = [[HexNav alloc] initWithRootViewController:[VC new]];
    nav.view.tintColor = amber;
    UINavigationBarAppearance *ap = [UINavigationBarAppearance new];
    [ap configureWithTransparentBackground];
    nav.navigationBar.standardAppearance = nav.navigationBar.scrollEdgeAppearance = ap;
    self.window.rootViewController = nav;
    [self.window makeKeyAndVisible];
    return YES;
}
@end
int main(int argc, char **argv) { @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"App"); } }
