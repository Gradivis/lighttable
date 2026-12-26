/* LightTable's C ABI over the LightCraft engine (engine/src/lib.rs). Hand-written: keep it in step with lib.rs.
   Every string in is NUL-terminated UTF-8 owned by the caller; every pointer out is owned by the caller and freed
   with the matching *_free function, once. No function panics across this boundary. */
#ifndef LIGHTTABLE_ENGINE_H
#define LIGHTTABLE_ENGINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct LtSession LtSession;

typedef struct LtImage {
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint64_t request_id;
    bool gpu_fallback;
    uint8_t *pixels;      /* RGBA8 sRGB display-encoded, pixels_len bytes (stride * height); NULL on error */
    size_t pixels_len;
    uint32_t *histogram;  /* histogram_len counts: r, g, b, then luma, each histogram_bins[channel] long */
    size_t histogram_len;
    uint32_t histogram_bins[4];
    char *error;          /* NULL on success; freed with the image */
} LtImage;

#define LT_RENDER_DRAFT 1u
#define LT_RENDER_NO_CROP 2u
/* G1b: the picture without Film Grain (composite first, then lt_grain_apply). */
#define LT_RENDER_NO_GRAIN 4u

/* config_json: {"memoryBudgetMb": 1024, "configDir": "/abs/folder", "lensDatabase": true}. NULL on failure. */
LtSession *lt_session_new(const char *config_json);
void lt_session_free(LtSession *session);

/* Starts GPU device creation and kernel compilation on a background thread (once per process). */
void lt_gpu_warm_up(void);

/* Returns {"ok":true,"result":...} or {"ok":false,"kind":...,"error":...}; free with lt_string_free.
   Only the commands in lib.rs ALLOWED run; "lt.replaceSettings" {id, settings} and "lt.look" {id, path, sidecar?}
   are the wrapper's own, as is "app.export" {id, target, format: jpeg|png, quality?, longEdge?, colorSpace?, bitDepth?,
   protect?}: a new file only, never a replaced one (engine/src/export.rs). */
char *lt_execute(LtSession *session, const char *command, const char *params_json);
void lt_string_free(char *s);

/* max_w or max_h 0: the photo's own size. Free with lt_image_free. */
LtImage *lt_render(LtSession *session, uint64_t photo_id, uint32_t max_w, uint32_t max_h, uint32_t flags, uint64_t request_id);
/* A loupe zoomed past fit: only the window x, y, w, h of the frame drawn at full_w x full_h, at that scale. A window
   that is the whole frame, or one the engine can't render alone (a spot or mask reads beyond it), gives the whole
   frame at full_w x full_h instead; tell which by the picture's size. Free with lt_image_free. */
LtImage *lt_render_region(LtSession *session, uint64_t photo_id, uint32_t full_w, uint32_t full_h, uint32_t x, uint32_t y,
                          uint32_t w, uint32_t h, uint32_t flags, uint64_t request_id);
/* Masks step 2: the same two pictures with one of the photo's masks (its id in "develop.get"'s masks, hidden or not) tinted
   red over them, and no Film Grain. Never kept as the photo's picture. An id that names no mask of the photo, or is past
   65535, is an error. Only for the screen: an export has no such option. Free with lt_image_free. */
LtImage *lt_render_mask(LtSession *session, uint64_t photo_id, uint32_t mask_id, uint32_t max_w, uint32_t max_h, uint32_t flags,
                        uint64_t request_id);
LtImage *lt_render_region_mask(LtSession *session, uint64_t photo_id, uint32_t mask_id, uint32_t full_w, uint32_t full_h,
                               uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t flags, uint64_t request_id);
void lt_image_free(LtImage *image);

#define LT_GRAIN_OK 0
#define LT_GRAIN_NO_ENGINE (-1)
#define LT_GRAIN_BAD_BUFFER (-2)
#define LT_GRAIN_PANIC (-3)

/* G1b: adds the photo's Film Grain ("lt.grain" {id, grain|null}) in place to buf: h rows of w pixels of channels (3, or 4
   with alpha left alone) display-encoded samples of bits (8, or 16 native-endian and 2-byte aligned), rows stride bytes
   apart, at origin_x, origin_y of an output frame full_w x full_h: the same grain lt_render and app.export add.
   LT_GRAIN_OK also when the photo has none. buf holds at least (h - 1) * stride + w * channels * bits / 8 bytes. */
int32_t lt_grain_apply(LtSession *session, uint64_t photo_id, void *buf, uint32_t w, uint32_t h, uint32_t stride,
                       uint32_t bits, uint32_t channels, uint32_t origin_x, uint32_t origin_y, uint32_t full_w,
                       uint32_t full_h);

/* LL-a: a Lighten or Average stack (engine/src/stack.rs), no session needed. params_json: {"sources": [abs, ...],
   "mode": "lighten"|"average", "target": "/abs/<first>-Lighten.dng", "colourFrom": "/abs/colour.dng"?}. Written as a
   new 16-bit linear DNG under target's name, or <stem>-2.dng and on (never replaced). progress(ctx, done, total) runs
   on the calling thread after each frame; return false to cancel. Returns {"ok":true,"result":{path, width, height,
   frames, mode, ms}} or {"ok":false,"kind":"refused"|"cancelled"|"failed"|...,"error":...}; free with lt_string_free. */
typedef bool (*LtStackProgress)(void *ctx, uint32_t done, uint32_t total);
char *lt_stack(const char *params_json, LtStackProgress progress, void *ctx);

#endif
