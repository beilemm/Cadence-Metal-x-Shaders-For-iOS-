#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef void (*mcm_frame_cb)(double target_timestamp, void *userdata);

// Call on the main thread. `uiview` is a UIView* owned by the launcher.
void *mcm_create(void *uiview);
void  mcm_destroy(void *host);
void  mcm_resize(void *host, int width_px, int height_px);
void  mcm_set_frame_callback(void *host, mcm_frame_cb cb, void *userdata); // CADisplayLink replacement for CVDisplayLink
void  mcm_set_preferred_fps(void *host, int fps);

// Replacement for the IOKit device queries (MTLDevice only, no IOKit on iOS).
void  mcm_device_info(void *host, char *out, size_t n);
int   mcm_supports_mesh_shaders(void *host);  // Apple7+ (A14/M1)
int   mcm_supports_metalfx_spatial(void *host);
#ifdef __cplusplus
}
#endif
