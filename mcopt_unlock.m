// mcopt_unlock.m - decouples the game's render rate from the screen's refresh rate.
//
// How it works:
//  1. -[CAMetalLayer nextDrawable] is swizzled. The game gets an OffscreenDrawable that
//     wraps a private texture from a small ring (never blocks on the screen).
//  2. -[MTLCommandBuffer presentDrawable:] (and the atTime / afterMinimumDuration variants)
//     is swizzled on the concrete command buffer class. For an OffscreenDrawable it does not
//     present; it adds a completed handler so the slot becomes READY when the GPU is done.
//  3. A CADisplayLink (preferred rate = the screen's max) picks the newest READY slot, takes
//     a REAL drawable, blits the slot into it and presents it. Older READY frames are dropped.
//  4. If no ring slot is free after ~20 ms, the game gets a real drawable (normal path).
//
// UNTESTED on a device. Set the environment variable MCOPT_UNLOCK_OFF=1 to disable it.
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import <unistd.h>

static const NSUInteger kSlotCount = 6;

typedef NS_ENUM(NSInteger, SlotState) { SlotFree = 0, SlotRendering, SlotReady, SlotBlitting };

@class OffscreenDrawable;
@class UnlockedMetalProxy;

@interface FrameSlot : NSObject
@property (nonatomic, strong) id<MTLTexture> tex;
@property (nonatomic, assign) SlotState state;
@property (nonatomic, assign) uint64_t seq;
@property (nonatomic, strong) OffscreenDrawable *drawable;
@property (nonatomic, strong) NSMutableArray *handlers;
@end
@implementation FrameSlot
@end

// ---- Fake drawable handed to the game -----------------------------------------------------
@interface OffscreenDrawable : NSObject <CAMetalDrawable>
@property (nonatomic, strong) id<MTLTexture> texture;
@property (nonatomic, weak) CAMetalLayer *layer;
@property (nonatomic, assign) NSUInteger drawableID;
@property (nonatomic, assign) CFTimeInterval presentedTime;
@property (nonatomic, strong) UnlockedMetalProxy *proxy;
@property (nonatomic, strong) FrameSlot *slot;
@property (nonatomic, assign) BOOL submitted;
- (void)attachToCommandBuffer:(id<MTLCommandBuffer>)cb;
@end

@interface UnlockedMetalProxy : NSObject
@property (nonatomic, weak) CAMetalLayer *layer;
- (instancetype)initWithLayer:(CAMetalLayer *)layer;
- (OffscreenDrawable *)acquire;
- (void)slotReady:(FrameSlot *)slot;
- (void)addHandler:(MTLDrawablePresentedHandler)block forDrawable:(OffscreenDrawable *)d;
@end

static id<CAMetalDrawable> (*orig_nextDrawable)(id, SEL);

static void fireItem(NSDictionary *item, CFTimeInterval t) {
    if (!item) return;
    id d = item[@"d"];
    OffscreenDrawable *od = [d isKindOfClass:[OffscreenDrawable class]] ? d : nil;
    if (od) od.presentedTime = t;
    for (MTLDrawablePresentedHandler h in item[@"h"]) {
        if (od) h(od);
    }
}

@implementation OffscreenDrawable

- (void)finish {
    @synchronized (self) {
        if (self.submitted) return;
        self.submitted = YES;
    }
    [self.proxy slotReady:self.slot];
}

- (void)attachToCommandBuffer:(id<MTLCommandBuffer>)cb {
    if (cb.status < MTLCommandBufferStatusCommitted) {
        [cb addCompletedHandler:^(id<MTLCommandBuffer> _Nonnull done) { [self finish]; }];
    } else {
        [self finish];   // already committed: cannot add a handler, so mark it ready now
    }
}

// Used only if the game calls these on the drawable itself instead of on a command buffer.
- (void)present { [self finish]; }
- (void)presentAtTime:(CFTimeInterval)t { [self finish]; }
- (void)presentAfterMinimumDuration:(CFTimeInterval)d { [self finish]; }
- (void)addPresentedHandler:(MTLDrawablePresentedHandler)block {
    if (block) [self.proxy addHandler:block forDrawable:self];
}
@end

// ---- Ring + display link ------------------------------------------------------------------
@implementation UnlockedMetalProxy {
    os_unfair_lock _lock;
    NSMutableArray<FrameSlot *> *_slots;
    uint64_t _seqCounter;
    uint64_t _shownSeq;
    CGSize _size;
    MTLPixelFormat _fmt;
    BOOL _blitInFlight;
    NSUInteger _drawableCounter;
    id<MTLDevice> _device;
    id<MTLCommandQueue> _blitQueue;
    CADisplayLink *_link;
}

- (instancetype)initWithLayer:(CAMetalLayer *)layer {
    if ((self = [super init])) {
        _layer = layer;
        _lock = OS_UNFAIR_LOCK_INIT;
        _device = layer.device ?: MTLCreateSystemDefaultDevice();
        _blitQueue = [_device newCommandQueue];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_link = [CADisplayLink displayLinkWithTarget:self selector:@selector(onDisplayLink:)];
            NSInteger maxFps = UIScreen.mainScreen.maximumFramesPerSecond;
            if (@available(iOS 15.0, *)) {
                self->_link.preferredFrameRateRange = CAFrameRateRangeMake(60, (float)maxFps, (float)maxFps);
            } else {
                self->_link.preferredFramesPerSecond = maxFps;
            }
            [self->_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        });
    }
    return self;
}

- (NSDictionary *)takeFireItemLocked:(FrameSlot *)s {
    NSDictionary *item = @{ @"d": s.drawable ?: (id)[NSNull null],
                            @"h": [s.handlers copy] ?: @[] };
    s.handlers = [NSMutableArray array];
    s.drawable = nil;
    return item;
}

- (void)ensureSlotsLocked:(CAMetalLayer *)layer {
    CGSize size = layer.drawableSize;
    MTLPixelFormat fmt = layer.pixelFormat;
    if (_slots.count == kSlotCount && CGSizeEqualToSize(size, _size) && fmt == _fmt) return;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                                                 width:(NSUInteger)size.width
                                                                                height:(NSUInteger)size.height
                                                                             mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = MTLStorageModePrivate;
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:kSlotCount];
    for (NSUInteger i = 0; i < kSlotCount; i++) {
        FrameSlot *s = [FrameSlot new];
        s.tex = [_device newTextureWithDescriptor:d];
        s.handlers = [NSMutableArray array];
        if (!s.tex) { _slots = nil; return; }
        [a addObject:s];
    }
    _slots = a;   // old slots stay alive only through frames still in flight
    _size = size;
    _fmt = fmt;
}

- (FrameSlot *)takeSlotLocked:(NSDictionary **)dropItem {
    for (FrameSlot *s in _slots) {
        if (s.state == SlotFree) { s.state = SlotRendering; return s; }
    }
    FrameSlot *oldest = nil;
    NSUInteger ready = 0;
    for (FrameSlot *s in _slots) {
        if (s.state == SlotReady) {
            ready++;
            if (!oldest || s.seq < oldest.seq) oldest = s;
        }
    }
    if (ready >= 2) {                      // keep the newest READY frame, recycle the oldest
        *dropItem = [self takeFireItemLocked:oldest];
        oldest.state = SlotRendering;
        return oldest;
    }
    return nil;
}

- (OffscreenDrawable *)acquire {
    CAMetalLayer *layer = self.layer;
    if (!layer) return nil;
    layer.framebufferOnly = NO;            // the real drawable must be a blit destination
    CGSize size = layer.drawableSize;
    if (size.width < 1 || size.height < 1) return nil;

    FrameSlot *slot = nil;
    NSDictionary *dropped = nil;
    for (int tries = 0; tries < 80 && !slot; tries++) {   // up to ~20 ms of back-pressure
        os_unfair_lock_lock(&_lock);
        [self ensureSlotsLocked:layer];
        slot = [self takeSlotLocked:&dropped];
        os_unfair_lock_unlock(&_lock);
        if (!slot) usleep(250);
    }
    if (dropped) fireItem(dropped, CACurrentMediaTime());
    if (!slot) return nil;

    OffscreenDrawable *d = [OffscreenDrawable new];
    d.texture = slot.tex;
    d.layer = layer;
    d.proxy = self;
    d.slot = slot;
    os_unfair_lock_lock(&_lock);
    d.drawableID = _drawableCounter++;
    slot.drawable = d;
    os_unfair_lock_unlock(&_lock);
    return d;
}

- (void)slotReady:(FrameSlot *)slot {
    os_unfair_lock_lock(&_lock);
    if (slot.state == SlotRendering) {
        slot.state = SlotReady;
        slot.seq = ++_seqCounter;
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)addHandler:(MTLDrawablePresentedHandler)block forDrawable:(OffscreenDrawable *)d {
    BOOL late = NO;
    os_unfair_lock_lock(&_lock);
    if (d.slot.drawable == d) [d.slot.handlers addObject:[block copy]];
    else late = YES;
    os_unfair_lock_unlock(&_lock);
    if (late) { d.presentedTime = CACurrentMediaTime(); block(d); }
}

- (void)abortBlit:(FrameSlot *)slot {
    os_unfair_lock_lock(&_lock);
    slot.state = SlotReady;
    _shownSeq = slot.seq - 1;
    _blitInFlight = NO;
    os_unfair_lock_unlock(&_lock);
}

- (void)blitDone:(FrameSlot *)slot {
    os_unfair_lock_lock(&_lock);
    NSDictionary *item = [self takeFireItemLocked:slot];
    slot.state = SlotFree;
    _blitInFlight = NO;
    os_unfair_lock_unlock(&_lock);
    fireItem(item, CACurrentMediaTime());
}

- (void)onDisplayLink:(CADisplayLink *)link {
    @autoreleasepool {
        CAMetalLayer *layer = self.layer;
        if (!layer) { [link invalidate]; return; }

        FrameSlot *slot = nil;
        NSMutableArray *dropped = [NSMutableArray array];
        os_unfair_lock_lock(&_lock);
        if (!_blitInFlight) {
            FrameSlot *best = nil;
            for (FrameSlot *s in _slots) {
                if (s.state == SlotReady && (!best || s.seq > best.seq)) best = s;
            }
            if (best && best.seq > _shownSeq) {
                for (FrameSlot *s in _slots) {
                    if (s.state == SlotReady && s != best) {
                        [dropped addObject:[self takeFireItemLocked:s]];
                        s.state = SlotFree;
                    }
                }
                best.state = SlotBlitting;
                _blitInFlight = YES;
                _shownSeq = best.seq;
                slot = best;
            }
        }
        os_unfair_lock_unlock(&_lock);
        for (NSDictionary *it in dropped) fireItem(it, CACurrentMediaTime());
        if (!slot) return;

        id<CAMetalDrawable> screen = orig_nextDrawable(layer, @selector(nextDrawable));
        if (!screen) { [self abortBlit:slot]; return; }

        id<MTLTexture> src = slot.tex, dst = screen.texture;
        if (src.width != dst.width || src.height != dst.height || src.pixelFormat != dst.pixelFormat) {
            [self abortBlit:slot];
            return;
        }

        id<MTLCommandBuffer> cmd = [_blitQueue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
        [blit copyFromTexture:src sourceSlice:0 sourceLevel:0
                 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(src.width, src.height, 1)
                    toTexture:dst destinationSlice:0 destinationLevel:0
            destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];
        [cmd presentDrawable:screen];      // a real drawable: passes through our hook untouched
        [cmd addCompletedHandler:^(id<MTLCommandBuffer> _Nonnull done) { [self blitDone:slot]; }];
        [cmd commit];
    }
}
@end

// ---- Hooks --------------------------------------------------------------------------------
static void (*orig_present1)(id, SEL, id);
static void (*orig_present2)(id, SEL, id, CFTimeInterval);

static void swz_present1(id self, SEL _cmd, id d) {
    if ([d isKindOfClass:[OffscreenDrawable class]]) {
        [(OffscreenDrawable *)d attachToCommandBuffer:self];
        return;
    }
    orig_present1(self, _cmd, d);
}
static void swz_present2(id self, SEL _cmd, id d, CFTimeInterval t) {
    if ([d isKindOfClass:[OffscreenDrawable class]]) {
        [(OffscreenDrawable *)d attachToCommandBuffer:self];
        return;
    }
    orig_present2(self, _cmd, d, t);
}

static void installCommandBufferHooks(id<MTLDevice> dev) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id<MTLCommandQueue> q = [dev newCommandQueue];
        Class cls = object_getClass([q commandBuffer]);   // the concrete class Metal really uses
        SEL s1 = @selector(presentDrawable:);
        SEL s2 = @selector(presentDrawable:atTime:);
        SEL s3 = @selector(presentDrawable:afterMinimumDuration:);
        Method m1 = class_getInstanceMethod(cls, s1);
        Method m2 = class_getInstanceMethod(cls, s2);
        Method m3 = class_getInstanceMethod(cls, s3);
        if (m1) { orig_present1 = (void *)method_getImplementation(m1); method_setImplementation(m1, (IMP)swz_present1); }
        // atTime: and afterMinimumDuration: have the same signature; share one saved IMP each
        if (m2) { orig_present2 = (void *)method_getImplementation(m2); method_setImplementation(m2, (IMP)swz_present2); }
        if (m3) {
            static void (*orig_present3)(id, SEL, id, CFTimeInterval);
            orig_present3 = (void *)method_getImplementation(m3);
            // forward to its own original, but still divert OffscreenDrawable
            IMP blockImp = imp_implementationWithBlock(^(id selfCB, id d, CFTimeInterval t) {
                if ([d isKindOfClass:[OffscreenDrawable class]]) {
                    [(OffscreenDrawable *)d attachToCommandBuffer:selfCB];
                    return;
                }
                orig_present3(selfCB, s3, d, t);
            });
            method_setImplementation(m3, blockImp);
        }
    });
}

static const void *kProxyKey = &kProxyKey;

static id<CAMetalDrawable> swz_nextDrawable(CAMetalLayer *self, SEL _cmd) {
    UnlockedMetalProxy *proxy = objc_getAssociatedObject(self, kProxyKey);
    if (!proxy) {
        @synchronized (self) {
            proxy = objc_getAssociatedObject(self, kProxyKey);
            if (!proxy) {
                proxy = [[UnlockedMetalProxy alloc] initWithLayer:self];
                objc_setAssociatedObject(self, kProxyKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
    id<MTLDevice> dev = self.device ?: MTLCreateSystemDefaultDevice();
    installCommandBufferHooks(dev);
    id<CAMetalDrawable> d = [proxy acquire];
    return d ?: orig_nextDrawable(self, _cmd);   // ring full: normal, blocking path
}

__attribute__((constructor))
static void mcopt_unlock_init(void) {
    if (getenv("MCOPT_UNLOCK_OFF")) return;
    Method m = class_getInstanceMethod([CAMetalLayer class], @selector(nextDrawable));
    if (!m) return;
    orig_nextDrawable = (void *)method_getImplementation(m);
    method_setImplementation(m, (IMP)swz_nextDrawable);
    NSLog(@"mcopt_unlock: nextDrawable swizzled");
}
