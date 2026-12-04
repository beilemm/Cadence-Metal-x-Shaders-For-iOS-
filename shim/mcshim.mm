// libmcshim.dylib -- iOS replacements for the few macOS-only symbols that
// Cadence's natives/libmcmetal.dylib imports:
//   AppKit    : NSScreen (class)
//   CoreGraphics: CGMainDisplayID
//   CoreVideo : CVDisplayLinkCreateWithCGDisplay / SetOutputCallback / Start
//   IOKit     : IOServiceMatching, IOServiceGetMatchingService(s), IOIteratorNext,
//               IOObjectRelease, IORegistryEntry*, IOServiceOpen, IOConnectCallStructMethod, kIOMainPortDefault
// CoreVideo is re-exported (see build flags), so the rest of CoreVideo still resolves.
//
// C symbols use __asm__ labels so we never clash with SDK headers.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreVideo/CoreVideo.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <string.h>

// ======================= AppKit: NSScreen =======================
@interface NSScreen : NSObject
+ (instancetype)mainScreen;
+ (NSArray *)screens;
- (NSInteger)maximumFramesPerSecond;
- (CGFloat)backingScaleFactor;
- (CGRect)frame;
- (CGRect)visibleFrame;
- (NSString *)localizedName;
- (CGFloat)maximumExtendedDynamicRangeColorComponentValue;
- (CGFloat)maximumPotentialExtendedDynamicRangeColorComponentValue;
@end

@implementation NSScreen
+ (instancetype)mainScreen { static NSScreen *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [NSScreen new]; }); return s; }
+ (NSArray *)screens { return @[ [self mainScreen] ]; }
- (NSInteger)maximumFramesPerSecond { return UIScreen.mainScreen.maximumFramesPerSecond; }
- (CGFloat)backingScaleFactor { return UIScreen.mainScreen.nativeScale; }
- (CGRect)frame { return UIScreen.mainScreen.bounds; }
- (CGRect)visibleFrame { return UIScreen.mainScreen.bounds; }
- (NSString *)localizedName { return UIDevice.currentDevice.name ?: @"iOS Display"; }
// EDR headroom: kept at 1.0 (SDR) on purpose; safe default.
- (CGFloat)maximumExtendedDynamicRangeColorComponentValue { return 1.0; }
- (CGFloat)maximumPotentialExtendedDynamicRangeColorComponentValue { return 1.0; }
// Anything else that exists on UIScreen is forwarded.
- (id)forwardingTargetForSelector:(SEL)s { return [UIScreen.mainScreen respondsToSelector:s] ? UIScreen.mainScreen : nil; }
@end

// ======================= CoreGraphics =======================
extern "C" uint32_t mcs_CGMainDisplayID(void) __asm__("_CGMainDisplayID");
extern "C" uint32_t mcs_CGMainDisplayID(void) { return 1; }

// ======================= CoreVideo: CVDisplayLink on CADisplayLink =======================
typedef CVReturn (*McsOutputCb)(void *link, const CVTimeStamp *now, const CVTimeStamp *out,
                                CVOptionFlags flagsIn, CVOptionFlags *flagsOut, void *ctx);

static void McsFillTS(CVTimeStamp *t, double sec, double dur) {
  static mach_timebase_info_data_t tb; static dispatch_once_t once;
  dispatch_once(&once, ^{ mach_timebase_info(&tb); });
  memset(t, 0, sizeof(*t));
  t->version = 0;
  t->videoTimeScale = 1000000000;
  t->videoTime = (int64_t)(sec * 1e9);
  t->hostTime = (uint64_t)(sec * 1e9 * (double)tb.denom / (double)tb.numer);
  t->rateScalar = 1.0;
  t->videoRefreshPeriod = (int64_t)(dur * 1e9);
  t->flags = (1ull << 0) | (1ull << 1) | (1ull << 3) | (1ull << 4); // video, host, refresh period, rate valid
}

@interface McsLink : NSObject {
 @public
  McsOutputCb cb; void *ctx; CADisplayLink *dl; NSThread *thread; volatile bool running;
}
- (void)start; - (void)stop; - (void)tick:(CADisplayLink *)l;
@end

@implementation McsLink
- (void)start {
  if (running) return;
  running = true;
  thread = [[NSThread alloc] initWithTarget:self selector:@selector(loop) object:nil];
  thread.name = @"CVDisplayLink";
  thread.qualityOfService = NSQualityOfServiceUserInteractive;
  [thread start];
}
- (void)stop { running = false; }
- (void)loop {
  @autoreleasepool {
    dl = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    NSInteger mx = UIScreen.mainScreen.maximumFramesPerSecond; // no 60/120 cap: ask for the panel's max
    dl.preferredFrameRateRange = CAFrameRateRangeMake(30, (float)mx, (float)mx);
    [dl addToRunLoop:[NSRunLoop currentRunLoop] forMode:NSRunLoopCommonModes];
  }
  while (running) {
    @autoreleasepool { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]]; }
  }
  [dl invalidate]; dl = nil;
}
- (void)tick:(CADisplayLink *)l {
  McsOutputCb f = cb; if (!f) return;
  CVTimeStamp now, out; CVOptionFlags fo = 0;
  McsFillTS(&now, l.timestamp, l.duration);
  McsFillTS(&out, l.targetTimestamp, l.duration);
  f((__bridge void *)self, &now, &out, 0, &fo, ctx);
}
@end

#define MCS_EXPORT(ret, name, args) \
  extern "C" ret mcs_##name args __asm__("_" #name); \
  extern "C" ret mcs_##name args

MCS_EXPORT(int32_t, CVDisplayLinkCreateWithCGDisplay, (uint32_t display, void **out)) {
  McsLink *l = [McsLink new]; *out = (__bridge_retained void *)l; return 0;
}
MCS_EXPORT(int32_t, CVDisplayLinkCreateWithActiveCGDisplays, (void **out)) {
  McsLink *l = [McsLink new]; *out = (__bridge_retained void *)l; return 0;
}
MCS_EXPORT(int32_t, CVDisplayLinkSetCurrentCGDisplay, (void *link, uint32_t display)) { return 0; }
MCS_EXPORT(int32_t, CVDisplayLinkSetOutputCallback, (void *link, McsOutputCb cb, void *ctx)) {
  McsLink *l = (__bridge McsLink *)link; l->ctx = ctx; l->cb = cb; return 0;
}
MCS_EXPORT(int32_t, CVDisplayLinkStart, (void *link)) { [(__bridge McsLink *)link start]; return 0; }
MCS_EXPORT(int32_t, CVDisplayLinkStop, (void *link)) { [(__bridge McsLink *)link stop]; return 0; }
MCS_EXPORT(uint8_t, CVDisplayLinkIsRunning, (void *link)) { return ((__bridge McsLink *)link)->running ? 1 : 0; }
MCS_EXPORT(void, CVDisplayLinkRelease, (void *link)) {
  McsLink *l = (__bridge McsLink *)link; [l stop]; l->cb = NULL; CFRelease(link);
}
MCS_EXPORT(void *, CVDisplayLinkRetain, (void *link)) { CFRetain(link); return link; }
MCS_EXPORT(double, CVDisplayLinkGetActualOutputVideoRefreshPeriod, (void *link)) {
  return 1.0 / (double)UIScreen.mainScreen.maximumFramesPerSecond;
}
MCS_EXPORT(CVTime, CVDisplayLinkGetNominalOutputVideoRefreshPeriod, (void *link)) {
  CVTime t; t.timeValue = 1; t.timeScale = (int32_t)UIScreen.mainScreen.maximumFramesPerSecond; t.flags = 0; return t;
}

// ======================= IOKit: stubs (macOS-only hardware stats; "not found") =======================
#define MCS_IO_NODEV   ((int32_t)0xe00002c0)
#define MCS_IO_UNSUPP  ((int32_t)0xe00002c7)

extern "C" const uint32_t mcs_kIOMainPortDefault __asm__("_kIOMainPortDefault");
extern "C" const uint32_t mcs_kIOMainPortDefault = 0;

MCS_EXPORT(CFMutableDictionaryRef, IOServiceMatching, (const char *name)) { return NULL; }
MCS_EXPORT(uint32_t, IOServiceGetMatchingService, (uint32_t port, CFDictionaryRef m)) { if (m) CFRelease(m); return 0; }
MCS_EXPORT(int32_t, IOServiceGetMatchingServices, (uint32_t port, CFDictionaryRef m, uint32_t *it)) {
  if (m) CFRelease(m); if (it) *it = 0; return MCS_IO_NODEV;
}
MCS_EXPORT(uint32_t, IOIteratorNext, (uint32_t it)) { return 0; }
MCS_EXPORT(int32_t, IOObjectRelease, (uint32_t o)) { return 0; }
MCS_EXPORT(CFTypeRef, IORegistryEntryCreateCFProperty, (uint32_t e, CFStringRef k, CFAllocatorRef a, uint32_t o)) { return NULL; }
MCS_EXPORT(uint32_t, IORegistryEntryFromPath, (uint32_t port, const char *path)) { return 0; }
MCS_EXPORT(int32_t, IOServiceOpen, (uint32_t svc, uint32_t task, uint32_t type, uint32_t *conn)) { if (conn) *conn = 0; return MCS_IO_UNSUPP; }
MCS_EXPORT(int32_t, IOConnectCallStructMethod, (uint32_t c, uint32_t sel, const void *in, size_t inSz, void *out, size_t *outSz)) { return MCS_IO_UNSUPP; }
