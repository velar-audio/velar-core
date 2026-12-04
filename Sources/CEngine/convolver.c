// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * convolver.c – siehe convolver.h
 *
 * Verfahren: Overlap-Save mit gleichmäßig partitionierter Impulsantwort und
 * Frequency-Domain-Delay-Line (FDL). FFT-Größe N = 2*B.
 * Pro Block: 1 FFT, P komplexe Multiply-Accumulates (nur Bins 0..N/2,
 * da das Signal reell ist), 1 IFFT.
 */
#include "convolver.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

struct Convolver {
    int B, N, P;
    int fdlPos;
    int pos;            /* Position im aktuellen Block */
    float *tw;          /* Twiddle-Faktoren, N/2 komplex */
    int   *rev;         /* Bit-Reverse-Tabelle, N */
    float *H;           /* P Spektren der IR-Partitionen, je N komplex */
    float *FDL;         /* P Eingangsspektren, je N komplex */
    float *timeBuf;     /* N reelle Samples: [vorheriger Block | aktueller Block] */
    float *work;        /* N komplex */
    float *acc;         /* N komplex */
    float *outBlock;    /* B Samples */
};

static int is_pow2(int x) { return x > 0 && (x & (x - 1)) == 0; }

/* In-place iterative Radix-2-FFT auf interleaved komplexen Daten. */
static void fft(float *d, int n, const float *tw, const int *rev, int inverse)
{
    for (int i = 0; i < n; i++) {
        int j = rev[i];
        if (i < j) {
            float tr = d[2*i], ti = d[2*i+1];
            d[2*i] = d[2*j]; d[2*i+1] = d[2*j+1];
            d[2*j] = tr;     d[2*j+1] = ti;
        }
    }
    const float sgn = inverse ? 1.0f : -1.0f;
    for (int len = 2; len <= n; len <<= 1) {
        int half = len >> 1, step = n / len;
        for (int i = 0; i < n; i += len) {
            for (int k = 0; k < half; k++) {
                float wr = tw[2*(k*step)];
                float wi = sgn * tw[2*(k*step)+1];
                float *a = d + 2*(i+k);
                float *b = d + 2*(i+k+half);
                float br = b[0]*wr - b[1]*wi;
                float bi = b[0]*wi + b[1]*wr;
                b[0] = a[0] - br; b[1] = a[1] - bi;
                a[0] += br;       a[1] += bi;
            }
        }
    }
}

Convolver *conv_create(const float *ir, int irLen, int blockSize)
{
    if (!ir || irLen <= 0 || !is_pow2(blockSize) || blockSize < 16 || blockSize > 16384)
        return NULL;
    Convolver *c = calloc(1, sizeof *c);
    if (!c) return NULL;
    c->B = blockSize;
    c->N = 2 * blockSize;
    c->P = (irLen + c->B - 1) / c->B;
    int N = c->N;

    c->tw       = malloc(sizeof(float) * N);          /* N/2 komplex */
    c->rev      = malloc(sizeof(int) * N);
    c->H        = calloc((size_t)c->P * N * 2, sizeof(float));
    c->FDL      = calloc((size_t)c->P * N * 2, sizeof(float));
    c->timeBuf  = calloc(N, sizeof(float));
    c->work     = calloc(N * 2, sizeof(float));
    c->acc      = calloc(N * 2, sizeof(float));
    c->outBlock = calloc(c->B, sizeof(float));
    if (!c->tw || !c->rev || !c->H || !c->FDL || !c->timeBuf || !c->work || !c->acc || !c->outBlock) {
        conv_destroy(c);
        return NULL;
    }

    for (int k = 0; k < N / 2; k++) {
        double a = 2.0 * M_PI * k / N;
        c->tw[2*k]   = (float)cos(a);
        c->tw[2*k+1] = (float)sin(a);
    }
    int bits = 0; while ((1 << bits) < N) bits++;
    for (int i = 0; i < N; i++) {
        int r = 0;
        for (int b = 0; b < bits; b++) if (i & (1 << b)) r |= 1 << (bits - 1 - b);
        c->rev[i] = r;
    }

    /* IR-Partitionen transformieren: [h_p (B Samples) | 0 (B Samples)] */
    for (int p = 0; p < c->P; p++) {
        float *Hp = c->H + (size_t)p * N * 2;
        for (int i = 0; i < c->B; i++) {
            int idx = p * c->B + i;
            Hp[2*i] = idx < irLen ? ir[idx] : 0.0f;
        }
        fft(Hp, N, c->tw, c->rev, 0);
    }
    return c;
}

void conv_destroy(Convolver *c)
{
    if (!c) return;
    free(c->tw); free(c->rev); free(c->H); free(c->FDL);
    free(c->timeBuf); free(c->work); free(c->acc); free(c->outBlock);
    free(c);
}

void conv_reset(Convolver *c)
{
    memset(c->FDL, 0, sizeof(float) * (size_t)c->P * c->N * 2);
    memset(c->timeBuf, 0, sizeof(float) * c->N);
    memset(c->outBlock, 0, sizeof(float) * c->B);
    c->pos = 0;
    c->fdlPos = 0;
}

int conv_latency(const Convolver *c) { return c->B; }

/* Eingangsblock transformieren und vorn in die FDL legen (hält den Verlauf aktuell) */
static void conv_input(Convolver *c)
{
    const int N = c->N, P = c->P;
    for (int i = 0; i < N; i++) { c->work[2*i] = c->timeBuf[i]; c->work[2*i+1] = 0.0f; }
    fft(c->work, N, c->tw, c->rev, 0);
    c->fdlPos = (c->fdlPos + P - 1) % P;              /* neuestes Spektrum vorn */
    memcpy(c->FDL + (size_t)c->fdlPos * N * 2, c->work, sizeof(float) * N * 2);
}

static void conv_block(Convolver *c)
{
    const int N = c->N, B = c->B, P = c->P, half = N / 2;

    conv_input(c);

    memset(c->acc, 0, sizeof(float) * N * 2);
    for (int p = 0; p < P; p++) {
        const float *X = c->FDL + (size_t)((c->fdlPos + p) % P) * N * 2;
        const float *H = c->H + (size_t)p * N * 2;
        float *A = c->acc;
        for (int k = 0; k <= half; k++) {
            float xr = X[2*k], xi = X[2*k+1], hr = H[2*k], hi = H[2*k+1];
            A[2*k]   += xr*hr - xi*hi;
            A[2*k+1] += xr*hi + xi*hr;
        }
    }
    /* Hermitesche Symmetrie für reelles Ergebnis */
    for (int k = 1; k < half; k++) {
        c->acc[2*(N-k)]   =  c->acc[2*k];
        c->acc[2*(N-k)+1] = -c->acc[2*k+1];
    }
    fft(c->acc, N, c->tw, c->rev, 1);

    const float scale = 1.0f / (float)N;
    for (int i = 0; i < B; i++) c->outBlock[i] = c->acc[2*(B+i)] * scale;

    memmove(c->timeBuf, c->timeBuf + B, sizeof(float) * B);
}

void conv_process_idle(Convolver *c, const float *in, int n)
{
    const int B = c->B;
    for (int i = 0; i < n; i++) {
        c->timeBuf[B + c->pos] = in[i];
        if (++c->pos == B) {
            c->pos = 0;
            conv_input(c);                             /* nur FFT des Eingangs: ~1/P der vollen Rechenzeit */
            memmove(c->timeBuf, c->timeBuf + B, sizeof(float) * B);
        }
    }
}

void conv_process(Convolver *c, const float *in, float *out, int n)
{
    const int B = c->B;
    for (int i = 0; i < n; i++) {
        float x = in[i];
        c->timeBuf[B + c->pos] = x;
        out[i] = c->outBlock[c->pos];
        if (++c->pos == B) { c->pos = 0; conv_block(c); }
    }
}
