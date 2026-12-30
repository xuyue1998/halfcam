// The new print engine is linked only into this private framework. Its C++
// and C entry points must never bind to the app's original Spektra engine.
#include "spk_engine.h"
#include "KumiLab.h"
#include <string.h>
#include <stdlib.h>
#include <TargetConditionals.h>
static _Thread_local int last_status;
static int (*submit)(void *);
static void (*failed)(int);
void kumi_register(int (*commit)(void *), void (*note)(int)) {
    submit = commit;
    failed = note;
}
int hc_spk_commit(void *buffer) { return submit && submit(buffer); }
void hc_spk_note_metal_error(int code) { if (failed) failed(code); }
int kumi_status(void) { return last_status; }
// 2.6 only renders complete frames up to 4032 px.
unsigned hc_frame_height(void) { return 0; }
unsigned hc_frame_offset(void) { return 0; }
unsigned hc_frame_row(void) { return 0; }
int hc_single_print_band(void) { return 0; }
int hc_center_meter_only(void) { return 0; }
double hc_frame_highlight(double value) { return -1.; }

// Engine operations, including reset, are serialized by SpektraEngine.lock.
static spk_engine *g_engine = NULL;

void kumi_reset(void) {
    if (g_engine) spk_engine_destroy(g_engine);
    g_engine = NULL;
}

static spk_engine *engine_handle(const char *resources_dir, void *device) {
    if (g_engine) return g_engine;
    const char *dir = resources_dir && resources_dir[0] ? resources_dir : "engine";
    g_engine = spk_engine_create(dir, device);
    return g_engine;
}

int kumi_ready(const char *resources_dir, void *device) {
    return engine_handle(resources_dir, device) != NULL;
}

int kumi_warm_up(const char *film_stock, const char *print_stock) {
    if (!g_engine) return -1;
    char *json = NULL;
    spk_status st = spk_warm_up(g_engine, film_stock, print_stock, &json);
    last_status = st;
    if (json) spk_string_free(json);
    return st == SPK_OK ? 0 : -1;
}

const char *kumi_last_error(void) {
    return spk_last_error(g_engine);
}

void *kumi_open(
    const float *rgb,
    uint32_t width,
    uint32_t height,
    const char *params_json
) {
    if (!rgb || !width || !height || !g_engine) return NULL;
    spk_image image;
    memset(&image, 0, sizeof image);
    image.data = rgb;
    image.width = width;
    image.height = height;
    image.channels = 3;
    char *opened = NULL;
    spk_session *session = spk_open(g_engine, &image, params_json, &opened);
    if (opened) spk_string_free(opened);
    if (!session) return NULL;
    char *solved = NULL;
    spk_status st = spk_solve(session, "both", &solved);
    last_status = st;
    if (solved) spk_string_free(solved);
    if (st != SPK_OK) {
        spk_session_release(session);
        return NULL;
    }
    return session;
}

int kumi_reprint(
    void *session,
    const char *tier,
    uint16_t **rgba,
    uint32_t *width,
    uint32_t *height,
    uint32_t *stride,
    void **texture,
    void **hold
) {
    if (rgba) *rgba = NULL;
    if (texture) *texture = NULL;
    if (hold) *hold = NULL;
    if (!session || !tier) return -1;
    spk_result *result = (spk_result *)calloc(1, sizeof(spk_result));
    if (!result) return -1;
    spk_status st = spk_reprint((spk_session *)session, tier, result);
    last_status = st;
    if (st != SPK_OK || !result->rgba16 || !result->width || !result->height) {
        spk_result_free(result);
        free(result);
        return -1;
    }
    if (rgba) *rgba = (uint16_t *)(uintptr_t)result->rgba16;
    if (width) *width = result->width;
    if (height) *height = result->height;
    if (stride) *stride = result->row_stride_px ? result->row_stride_px : result->width;
    // On the simulator, the result owns a buffer backing rgba16 instead of a texture.
#if !TARGET_OS_SIMULATOR
    if (texture) *texture = result->texture;
#endif
    if (hold) *hold = result;
    else {
        spk_result_free(result);
        free(result);
        return -1;
    }
    return 0;
}

void kumi_result_free(void *hold) {
    if (!hold) return;
    spk_result *result = (spk_result *)hold;
    spk_result_free(result);
    free(result);
}

void kumi_close(void *session) {
    if (session) spk_session_release((spk_session *)session);
}
