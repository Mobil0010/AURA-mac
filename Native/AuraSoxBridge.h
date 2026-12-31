#ifndef AURA_SOX_BRIDGE_H
#define AURA_SOX_BRIDGE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

void *aura_sox_create64(int in_rate, int out_rate, int channels, int quality, double phase, double cutoff);
size_t aura_sox_process64(void *handle, const double *in_buf, size_t in_frames, double *out_buf, size_t out_capacity_frames);
void aura_sox_destroy(void *handle);

void *aura_sox_create32(int in_rate, int out_rate, int channels, int quality, double phase, double cutoff);
size_t aura_sox_process32(void *handle, const float *in_buf, size_t in_frames, float *out_buf, size_t out_capacity_frames);

#ifdef __cplusplus
}
#endif

#endif
