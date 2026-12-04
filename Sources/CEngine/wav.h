// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* wav.h – minimaler WAV-Leser/-Schreiber (PCM 16/24/32 Bit, Float 32/64, Extensible) */
#ifndef WAV_H
#define WAV_H

typedef struct {
    int    channels;
    int    frames;
    int    sampleRate;
    float **data;   /* data[ch][frame], deinterleaved */
} WavData;

/* Gibt 0 bei Erfolg zurück, sonst -1 (Fehlertext in err, falls != NULL). */
int  wav_read(const char *path, WavData *out, char *err, int errLen);
/* Schreibt 32-Bit-Float-WAV. */
int  wav_write_float(const char *path, float *const *data, int channels, int frames, int sampleRate);
void wav_free(WavData *w);
/* Liest nur den Header. 0 = ok */
int  wav_probe(const char *path, int *channels, int *frames, int *sampleRate);

#endif
