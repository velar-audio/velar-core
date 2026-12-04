// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

#include "resample.h"
#include <stdlib.h>
#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static double bessel_i0(double x)
{
    double sum = 1.0, term = 1.0, q = x * x / 4.0;
    for (int k = 1; k < 50; k++) {
        term *= q / ((double)k * k);
        sum += term;
        if (term < 1e-12 * sum) break;
    }
    return sum;
}

float *vc_resample_ir(const float *in, int n, double srIn, double srOut, int *outN)
{
    const double r = srOut / srIn;
    const double fc = (r < 1.0 ? r : 1.0) * 0.97;   /* Grenzfrequenz relativ zur Eingangs-Nyquist */
    const int    zc = 32;                            /* Nulldurchgänge je Seite */
    const double W = zc / fc;                        /* halbe Kernelbreite in Eingangssamples */
    const double beta = 9.0, i0b = bessel_i0(beta);
    const double scale = 1.0 / r;                    /* IR: h_d[n] = T * h(nT) */

    enum { TAB = 4096 };
    static double winTab[TAB + 2];
    for (int i = 0; i <= TAB + 1; i++) {
        double u = (double)i / TAB;
        winTab[i] = u >= 1.0 ? 0.0 : bessel_i0(beta * sqrt(1.0 - u * u)) / i0b;
    }

    int m = (int)ceil(n * r);
    if (m < 1) m = 1;
    float *out = calloc(m, sizeof(float));
    if (!out) return NULL;

    for (int j = 0; j < m; j++) {
        double t = j / r;
        int k0 = (int)floor(t - W) + 1, k1 = (int)floor(t + W);
        if (k0 < 0) k0 = 0;
        if (k1 > n - 1) k1 = n - 1;
        double acc = 0.0;
        for (int k = k0; k <= k1; k++) {
            double x = t - k;
            double s = fc * x;
            double sinc = fabs(s) < 1e-12 ? 1.0 : sin(M_PI * s) / (M_PI * s);
            double u = fabs(x) / W * TAB;
            int ui = (int)u;
            if (ui >= TAB) continue;
            double fr = u - ui;
            double win = winTab[ui] + (winTab[ui + 1] - winTab[ui]) * fr;
            acc += in[k] * fc * sinc * win;
        }
        out[j] = (float)(acc * scale);
    }
    *outN = m;
    return out;
}
