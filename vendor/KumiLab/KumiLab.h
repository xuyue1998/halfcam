#pragma once
#include <stdint.h>
void kumi_register(int (*commit)(void *), void (*note)(int));
int kumi_status(void);
void kumi_reset(void);
int kumi_ready(const char *resources_dir, void *device);
int kumi_warm_up(const char *film_stock, const char *print_stock);
const char *kumi_last_error(void);

void *kumi_open(
    const float *rgb,
    uint32_t width,
    uint32_t height,
    const char *params_json
);

int kumi_reprint(
    void *session,
    const char *tier,
    uint16_t **rgba,
    uint32_t *width,
    uint32_t *height,
    uint32_t *stride,
    void **texture,
    void **hold
);

void kumi_result_free(void *hold);
void kumi_close(void *session);
