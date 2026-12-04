// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

#include "wav.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

static uint32_t rd32(const unsigned char *p) { return p[0] | (p[1]<<8) | (p[2]<<16) | ((uint32_t)p[3]<<24); }
static uint16_t rd16(const unsigned char *p) { return (uint16_t)(p[0] | (p[1]<<8)); }

static int fail(char *err, int len, const char *msg)
{
    if (err && len > 0) { strncpy(err, msg, len - 1); err[len - 1] = 0; }
    return -1;
}

int wav_read(const char *path, WavData *out, char *err, int errLen)
{
    memset(out, 0, sizeof *out);
    FILE *f = fopen(path, "rb");
    if (!f) return fail(err, errLen, "File cannot be opened");

    unsigned char hdr[12];
    if (fread(hdr, 1, 12, f) != 12 || memcmp(hdr, "RIFF", 4) || memcmp(hdr + 8, "WAVE", 4)) {
        fclose(f); return fail(err, errLen, "Not a RIFF/WAVE file");
    }

    int fmtTag = 0, ch = 0, sr = 0, bits = 0, haveFmt = 0;
    unsigned char *raw = NULL; uint32_t rawLen = 0;
    unsigned char ck[8];
    while (fread(ck, 1, 8, f) == 8) {
        uint32_t sz = rd32(ck + 4);
        if (!memcmp(ck, "fmt ", 4)) {
            unsigned char fmt[64] = {0};
            uint32_t n = sz < sizeof fmt ? sz : sizeof fmt;
            if (fread(fmt, 1, n, f) != n) break;
            if (sz > n) fseek(f, sz - n, SEEK_CUR);
            fmtTag = rd16(fmt); ch = rd16(fmt + 2); sr = (int)rd32(fmt + 4); bits = rd16(fmt + 14);
            if (fmtTag == 0xFFFE && n >= 26) fmtTag = rd16(fmt + 24); /* Subformat-GUID */
            haveFmt = 1;
        } else if (!memcmp(ck, "data", 4)) {
            raw = malloc(sz ? sz : 1);
            if (!raw) { fclose(f); return fail(err, errLen, "Out of memory"); }
            rawLen = (uint32_t)fread(raw, 1, sz, f);
            break;
        } else {
            fseek(f, sz + (sz & 1), SEEK_CUR);
        }
        if (sz & 1 && memcmp(ck, "fmt ", 4) == 0) fseek(f, 1, SEEK_CUR);
    }
    fclose(f);
    if (!haveFmt || !raw) { free(raw); return fail(err, errLen, "fmt or data chunk missing"); }
    if (ch < 1 || ch > 64) { free(raw); return fail(err, errLen, "Invalid channel count"); }

    int bps = bits / 8;
    int okFmt = (fmtTag == 1 && (bits == 16 || bits == 24 || bits == 32)) ||
                (fmtTag == 3 && (bits == 32 || bits == 64));
    if (!okFmt) { free(raw); return fail(err, errLen, "Unsupported sample format"); }

    int frames = (int)(rawLen / (uint32_t)(bps * ch));
    out->channels = ch; out->frames = frames; out->sampleRate = sr;
    out->data = calloc(ch, sizeof(float *));
    for (int c = 0; c < ch; c++) out->data[c] = malloc(sizeof(float) * (frames ? frames : 1));

    for (int i = 0; i < frames; i++) {
        for (int c = 0; c < ch; c++) {
            const unsigned char *p = raw + ((size_t)i * ch + c) * bps;
            float v = 0;
            if (fmtTag == 1) {
                if (bits == 16) v = (int16_t)rd16(p) / 32768.0f;
                else if (bits == 24) { int32_t s = (p[0] << 8) | (p[1] << 16) | ((int32_t)p[2] << 24); v = (s >> 8) / 8388608.0f; }
                else v = (int32_t)rd32(p) / 2147483648.0f;
            } else if (bits == 32) {
                uint32_t u = rd32(p); float fl; memcpy(&fl, &u, 4); v = fl;
            } else {
                uint64_t u = rd32(p) | ((uint64_t)rd32(p + 4) << 32); double d; memcpy(&d, &u, 8); v = (float)d;
            }
            out->data[c][i] = v;
        }
    }
    free(raw);
    return 0;
}

static void wr32(FILE *f, uint32_t v) { unsigned char b[4] = { v, v>>8, v>>16, v>>24 }; fwrite(b, 1, 4, f); }
static void wr16(FILE *f, uint16_t v) { unsigned char b[2] = { v, v>>8 }; fwrite(b, 1, 2, f); }

int wav_write_float(const char *path, float *const *data, int channels, int frames, int sampleRate)
{
    FILE *f = fopen(path, "wb");
    if (!f) return -1;
    uint32_t dataLen = (uint32_t)frames * channels * 4;
    fwrite("RIFF", 1, 4, f); wr32(f, 36 + dataLen); fwrite("WAVE", 1, 4, f);
    fwrite("fmt ", 1, 4, f); wr32(f, 16); wr16(f, 3); wr16(f, (uint16_t)channels);
    wr32(f, (uint32_t)sampleRate); wr32(f, (uint32_t)sampleRate * channels * 4);
    wr16(f, (uint16_t)(channels * 4)); wr16(f, 32);
    fwrite("data", 1, 4, f); wr32(f, dataLen);
    for (int i = 0; i < frames; i++)
        for (int c = 0; c < channels; c++) {
            uint32_t u; memcpy(&u, &data[c][i], 4); wr32(f, u);
        }
    fclose(f);
    return 0;
}

void wav_free(WavData *w)
{
    if (!w->data) return;
    for (int c = 0; c < w->channels; c++) free(w->data[c]);
    free(w->data);
    w->data = NULL;
}

int wav_probe(const char *path, int *channels, int *frames, int *sampleRate)
{
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    unsigned char hdr[12];
    if (fread(hdr, 1, 12, f) != 12 || memcmp(hdr, "RIFF", 4) || memcmp(hdr + 8, "WAVE", 4)) { fclose(f); return -1; }
    int ch = 0, sr = 0, bits = 0, haveFmt = 0;
    unsigned char ck[8];
    while (fread(ck, 1, 8, f) == 8) {
        uint32_t sz = rd32(ck + 4);
        if (!memcmp(ck, "fmt ", 4)) {
            unsigned char fmt[16];
            if (sz < 16 || fread(fmt, 1, 16, f) != 16) break;
            ch = rd16(fmt + 2); sr = (int)rd32(fmt + 4); bits = rd16(fmt + 14); haveFmt = 1;
            fseek(f, (long)(sz - 16 + (sz & 1)), SEEK_CUR);
        } else if (!memcmp(ck, "data", 4)) {
            fclose(f);
            if (!haveFmt || ch < 1 || bits < 8) return -1;
            *channels = ch; *sampleRate = sr; *frames = (int)(sz / (uint32_t)(ch * (bits / 8)));
            return 0;
        } else {
            fseek(f, (long)(sz + (sz & 1)), SEEK_CUR);
        }
    }
    fclose(f);
    return -1;
}
