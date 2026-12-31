#include "AuraSoxBridge.h"
#include "soxr.h"
#include <stdlib.h>

typedef struct {
    soxr_t stream;
    unsigned channels;
    int is_double;
} AuraSox;

void *aura_sox_create64(int in_rate, int out_rate, int channels, int quality, double phase, double cutoff) {
    if (in_rate < 8000 || out_rate < 8000 || channels < 1 || channels > 8 ||
        phase < 0.0 || phase > 100.0 || cutoff < 80.0 || cutoff > 99.0) {
        return NULL;
    }
    soxr_error_t err = NULL;
    soxr_io_spec_t io = soxr_io_spec(SOXR_FLOAT64_I, SOXR_FLOAT64_I);
    soxr_quality_spec_t q = soxr_quality_spec((unsigned long)quality, 0);
    q.phase_response = phase;
    q.passband_end = cutoff / 100.0;
    soxr_runtime_spec_t rt = soxr_runtime_spec(1);
    soxr_t stream = soxr_create((double)in_rate, (double)out_rate, (unsigned)channels, &err, &io, &q, &rt);
    if (err || !stream) return NULL;
    AuraSox *s = (AuraSox *)malloc(sizeof(AuraSox));
    if (!s) {
        soxr_delete(stream);
        return NULL;
    }
    s->stream = stream;
    s->channels = (unsigned)channels;
    s->is_double = 1;
    return s;
}

size_t aura_sox_process64(void *handle, const double *in_buf, size_t in_frames, double *out_buf, size_t out_capacity_frames) {
    AuraSox *s = (AuraSox *)handle;
    if (!s || !s->is_double || !out_buf || out_capacity_frames == 0) return 0;
    size_t total_out = 0;
    size_t at = 0;
    while (total_out < out_capacity_frames) {
        size_t used = 0, made = 0;
        const double *src = in_buf ? (in_buf + at * s->channels) : NULL;
        size_t rem_in = in_buf ? (in_frames - at) : 0;
        soxr_error_t err = soxr_process(
            s->stream,
            src,
            rem_in,
            &used,
            out_buf + total_out * s->channels,
            out_capacity_frames - total_out,
            &made
        );
        if (err) break;
        at += used;
        total_out += made;
        if (in_buf && at >= in_frames) break;
        if (!in_buf && made == 0) break;
        if (used == 0 && made == 0) break;
    }
    return total_out;
}

void *aura_sox_create32(int in_rate, int out_rate, int channels, int quality, double phase, double cutoff) {
    if (in_rate < 8000 || out_rate < 8000 || channels < 1 || channels > 8 ||
        phase < 0.0 || phase > 100.0 || cutoff < 80.0 || cutoff > 99.0) {
        return NULL;
    }
    soxr_error_t err = NULL;
    soxr_io_spec_t io = soxr_io_spec(SOXR_FLOAT32_I, SOXR_FLOAT32_I);
    soxr_quality_spec_t q = soxr_quality_spec((unsigned long)quality, 0);
    q.phase_response = phase;
    q.passband_end = cutoff / 100.0;
    soxr_runtime_spec_t rt = soxr_runtime_spec(1);
    soxr_t stream = soxr_create((double)in_rate, (double)out_rate, (unsigned)channels, &err, &io, &q, &rt);
    if (err || !stream) return NULL;
    AuraSox *s = (AuraSox *)malloc(sizeof(AuraSox));
    if (!s) {
        soxr_delete(stream);
        return NULL;
    }
    s->stream = stream;
    s->channels = (unsigned)channels;
    s->is_double = 0;
    return s;
}

size_t aura_sox_process32(void *handle, const float *in_buf, size_t in_frames, float *out_buf, size_t out_capacity_frames) {
    AuraSox *s = (AuraSox *)handle;
    if (!s || s->is_double || !out_buf || out_capacity_frames == 0) return 0;
    size_t total_out = 0;
    size_t at = 0;
    while (total_out < out_capacity_frames) {
        size_t used = 0, made = 0;
        const float *src = in_buf ? (in_buf + at * s->channels) : NULL;
        size_t rem_in = in_buf ? (in_frames - at) : 0;
        soxr_error_t err = soxr_process(
            s->stream,
            src,
            rem_in,
            &used,
            out_buf + total_out * s->channels,
            out_capacity_frames - total_out,
            &made
        );
        if (err) break;
        at += used;
        total_out += made;
        if (in_buf && at >= in_frames) break;
        if (!in_buf && made == 0) break;
        if (used == 0 && made == 0) break;
    }
    return total_out;
}

void aura_sox_destroy(void *handle) {
    AuraSox *s = (AuraSox *)handle;
    if (!s) return;
    if (s->stream) soxr_delete(s->stream);
    free(s);
}
