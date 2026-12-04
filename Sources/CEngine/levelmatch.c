// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * levelmatch.c – siehe levelmatch.h
 */
#include "levelmatch.h"
#include "eq.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

/* einfache Radix-2-FFT (double, in place, re/im verschachtelt) */
static void fft(double *x, int N)
{
    for (int i = 1, j = 0; i < N; i++) {
        int bit = N >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            double t = x[2*i]; x[2*i] = x[2*j]; x[2*j] = t;
            t = x[2*i+1]; x[2*i+1] = x[2*j+1]; x[2*j+1] = t;
        }
    }
    for (int len = 2; len <= N; len <<= 1) {
        const double ang = -2.0 * M_PI / len;
        const double wr0 = cos(ang), wi0 = sin(ang);
        for (int i = 0; i < N; i += len) {
            double wr = 1.0, wi = 0.0;
            for (int k = 0; k < len / 2; k++) {
                double *a = x + 2 * (i + k), *b = x + 2 * (i + k + len / 2);
                const double tr = b[0] * wr - b[1] * wi, ti = b[0] * wi + b[1] * wr;
                b[0] = a[0] - tr; b[1] = a[1] - ti;
                a[0] += tr; a[1] += ti;
                const double nwr = wr * wr0 - wi * wi0;
                wi = wr * wi0 + wi * wr0; wr = nwr;
            }
        }
    }
}

/* K-Bewertung (ITU-R BS.1770) als analoges Vorbild: Höhen-Kuhschwanz + Hochpass.
 * Eckfrequenzen, Gain und Güte wie in loudness.c (aus libebur128, Jan Kokemüller, MIT – siehe THIRD_PARTY_NOTICES.md) */
static double k_weight2(double f)
{
    const double db = eq_analog_db(VC_EQ_HIGHSHELF, 1681.974450955533, 3.999843853973347, 0.7071752369554196, f)
                    + eq_analog_db(VC_EQ_HIGHPASS, 38.13547087602444, 0.0, 0.5003270373238773, f);
    return pow(10.0, db / 10.0);
}

static double xo_weight2(const VCSpeaker *xo, int nxo, double f, double sr)
{
    if (!xo || nxo < 1) return 1.0;
    /* Abdeckung: Summe der Beträge, höchstens 1 (Linkwitz-Riley: je −6 dB an der Trennfrequenz → zusammen 1) */
    double sum = 0.0;
    for (int k = 0; k < nxo; k++) {
        double g = 1.0, re, im;
        if (xo[k].hpType != VC_XO_OFF) { vc_crossover_response(xo[k].hpType, 1, xo[k].hpHz, sr, f, &re, &im); g *= sqrt(re * re + im * im); }
        if (xo[k].lpType != VC_XO_OFF) { vc_crossover_response(xo[k].lpType, 0, xo[k].lpHz, sr, f, &re, &im); g *= sqrt(re * re + im * im); }
        sum += g;
    }
    return sum >= 1.0 ? 1.0 : sum * sum;
}

double lm_power_gain(const float *h, int n, double sr, const VCSpeaker *xo, int nxo)
{
    if (!h || n < 1) return -1.0;
    if (!(sr > 0)) sr = 48000.0;
    int N = 1;
    while (N < n || N < (int)sr) N <<= 1;                    /* Auflösung < 1 Hz auch bei 20 Hz */
    double *x = calloc((size_t)N * 2, sizeof(double));
    if (!x) return -1.0;
    for (int i = 0; i < n; i++) x[2 * i] = h[i];
    fft(x, N);
    const double fHi = sr * 0.49 < 20000.0 ? sr * 0.49 : 20000.0;
    double num = 0.0, den = 0.0;
    for (int k = 1; k < N / 2; k++) {
        const double f = (double)k * sr / N;
        if (f < 20.0 || f > fHi) continue;
        const double w = k_weight2(f) * xo_weight2(xo, nxo, f, sr) / f;   /* rosa: gleiche Energie je Oktave */
        num += w * (x[2 * k] * x[2 * k] + x[2 * k + 1] * x[2 * k + 1]);
        den += w;
    }
    free(x);
    return den > 0 ? num / den : -1.0;
}
