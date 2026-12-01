// iOS host layer: CAMetalLayer + CADisplayLink + capability queries.
// Replaces the AppKit / CVDisplayLink / IOKit parts of the macOS build.
#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>
#include <stdio.h>
#include "mcm.h"

@interface MCMLinkTarget : NSObject {
@public
  mcm_frame_cb cb;
  void *ud;
}
- (void)tick:(CADisplayLink *)l;
@end
@implementation MCMLinkTarget
- (void)tick:(CADisplayLink *)l { if (cb) cb(l.targetTimestamp, ud); }
@end

struct MCMHost {
  id<MTLDevice> device;
  id<MTLCommandQueue> queue;
  CAMetalLayer *layer;
  CADisplayLink *link;
  MCMLinkTarget *target;
};

void *mcm_create(void *uiview) {
  @autoreleasepool {
    UIView *view = (__bridge UIView *)uiview;
    MCMHost *h = new MCMHost();
    h->device = MTLCreateSystemDefaultDevice();
    if (!h->device) { delete h; return nullptr; }
    h->queue = [h->device newCommandQueue];
    h->layer = [CAMetalLayer layer];
    h->layer.device = h->device;
    h->layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    h->layer.framebufferOnly = NO;
    h->layer.frame = view.bounds;
    h->layer.contentsScale = view.contentScaleFactor;
    [view.layer addSublayer:h->layer];
    h->target = [MCMLinkTarget new];
    h->link = [CADisplayLink displayLinkWithTarget:h->target selector:@selector(tick:)];
    [h->link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    h->link.paused = YES;
    return h;
  }
}

void mcm_destroy(void *host) {
  MCMHost *h = (MCMHost *)host;
  if (!h) return;
  [h->link invalidate];
  [h->layer removeFromSuperlayer];
  delete h;
}

void mcm_resize(void *host, int w, int hpx) {
  MCMHost *h = (MCMHost *)host;
  h->layer.drawableSize = CGSizeMake(w, hpx);
}

void mcm_set_frame_callback(void *host, mcm_frame_cb cb, void *ud) {
  MCMHost *h = (MCMHost *)host;
  h->target->cb = cb;
  h->target->ud = ud;
  h->link.paused = (cb == nullptr);
}

void mcm_set_preferred_fps(void *host, int fps) {
  MCMHost *h = (MCMHost *)host;
  h->link.preferredFramesPerSecond = fps;
}

void mcm_device_info(void *host, char *out, size_t n) {
  MCMHost *h = (MCMHost *)host;
  snprintf(out, n, "%s unified=%d maxWS=%llu apple7=%d apple9=%d",
           h->device.name.UTF8String, (int)h->device.hasUnifiedMemory,
           (unsigned long long)h->device.recommendedMaxWorkingSetSize,
           (int)[h->device supportsFamily:MTLGPUFamilyApple7],
           (int)[h->device supportsFamily:MTLGPUFamilyApple9]);
}

int mcm_supports_mesh_shaders(void *host) {
  return [((MCMHost *)host)->device supportsFamily:MTLGPUFamilyApple7];
}

int mcm_supports_metalfx_spatial(void *host) {
  return [MTLFXSpatialScalerDescriptor supportsDevice:((MCMHost *)host)->device];
}
