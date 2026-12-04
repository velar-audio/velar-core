// SPDX-License-Identifier: GPL-3.0-or-later AND MIT
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)
// Copyright (c) 2011 Jan Kokemüller – K-weighting filter design in design(), from libebur128 (MIT, see THIRD_PARTY_NOTICES.md)

#include "loudness.h"
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

/* Histogramm der Blocklautheit: -70 … +10 LUFS in 0,01-LU-Schritten.
 * Quantisierungsfehler des Integrated-Werts < 0,005 LU, Speicher konstant (keine Liste aller Blöcke). */
#define HIST_MIN   (-70.0)
#define HIST_STEP  (0.01)
#define HIST_BINS  8000
#define SUB_RING   32          /* >= 30 Teilblöcke à 100 ms für Short-term */

typedef struct { double b0, b1, b2, a1, a2; } Coef;

struct Loudness {
    double sr;
    Coef   pre, rlb;
    double s[2][4];            /* TDF-II-Zustände je Kanal: pre z1,z2 / rlb z1,z2 */

    int    subLen, subPos;
    double subAcc;
    double sub[SUB_RING];
    int    subIdx;
    long   subCount;

    uint32_t hist[HIST_BINS];
    double   binEnergy[HIST_BINS];
    double   absSum;           /* Summe der Energien aller Blöcke über dem absoluten Gate */
    uint64_t absCnt;

    double momentary, shortterm, integrated;
    double seconds;
};

/* K-Bewertungsfilter nach ITU-R BS.1770 für jede Sample-Rate.
 * Auslegung und Konstanten übernommen aus libebur128 (ebur128_init_filter),
 * Copyright (c) 2011 Jan Kokemüller, MIT-Lizenz – Lizenztext in THIRD_PARTY_NOTICES.md.
 * Hier als zwei getrennte Biquads (TDF II) statt eines Filters 4. Ordnung. */
static void design(Loudness *m, double sr)
{
    /* Stufe 1: Hochregal (Kopf-Effekt) */
    double f0 = 1681.974450955533, G = 3.999843853973347, Q = 0.7071752369554196;
    double K = tan(M_PI * f0 / sr);
    double Vh = pow(10.0, G / 20.0), Vb = pow(Vh, 0.4996667741545416);
    double a0 = 1.0 + K / Q + K * K;
    m->pre.b0 = (Vh + Vb * K / Q + K * K) / a0;
    m->pre.b1 = 2.0 * (K * K - Vh) / a0;
    m->pre.b2 = (Vh - Vb * K / Q + K * K) / a0;
    m->pre.a1 = 2.0 * (K * K - 1.0) / a0;
    m->pre.a2 = (1.0 - K / Q + K * K) / a0;

    /* Stufe 2: RLB-Hochpass */
    f0 = 38.13547087602444; Q = 0.5003270373238773;
    K = tan(M_PI * f0 / sr);
    a0 = 1.0 + K / Q + K * K;
    m->rlb.b0 = 1.0; m->rlb.b1 = -2.0; m->rlb.b2 = 1.0;
    m->rlb.a1 = 2.0 * (K * K - 1.0) / a0;
    m->rlb.a2 = (1.0 - K / Q + K * K) / a0;
}

Loudness *lufs_create(double sampleRate)
{
    Loudness *m = calloc(1, sizeof *m);
    if (!m) return NULL;
    for (int i = 0; i < HIST_BINS; i++) {
        double center = HIST_MIN + (i + 0.5) * HIST_STEP;
        m->binEnergy[i] = pow(10.0, (center + 0.691) / 10.0);
    }
    lufs_set_rate(m, sampleRate);
    lufs_reset(m);
    return m;
}

void lufs_destroy(Loudness *m) { free(m); }

void lufs_set_rate(Loudness *m, double sampleRate)
{
    if (sampleRate < 8000) sampleRate = 48000;
    m->sr = sampleRate;
    design(m, sampleRate);
    memset(m->s, 0, sizeof m->s);
    m->subLen = (int)lround(sampleRate * 0.1);
    m->subPos = 0; m->subAcc = 0; m->subIdx = 0; m->subCount = 0;
    memset(m->sub, 0, sizeof m->sub);
}

void lufs_reset(Loudness *m)
{
    memset(m->hist, 0, sizeof m->hist);
    m->absSum = 0; m->absCnt = 0;
    m->subPos = 0; m->subAcc = 0; m->subIdx = 0; m->subCount = 0;
    memset(m->sub, 0, sizeof m->sub);
    m->momentary = m->shortterm = m->integrated = -HUGE_VAL;
    m->seconds = 0;
}

static inline double tdf2(const Coef *c, double *z, double x)
{
    double y = c->b0 * x + z[0];
    z[0] = c->b1 * x - c->a1 * y + z[1];
    z[1] = c->b2 * x - c->a2 * y;
    return y;
}

static double sum_last(const Loudness *m, int count)
{
    double s = 0;
    for (int k = 1; k <= count; k++) s += m->sub[(m->subIdx - k + SUB_RING) % SUB_RING];
    return s;
}

static double to_lufs(double meanSquareSum)
{
    return meanSquareSum > 0 ? -0.691 + 10.0 * log10(meanSquareSum) : -HUGE_VAL;
}

static void update_integrated(Loudness *m)
{
    if (m->absCnt == 0) { m->integrated = -HUGE_VAL; return; }
    /* relatives Gate: 10 LU unter der Lautheit aller absolut-gegateten Blöcke */
    double rel = to_lufs(m->absSum / (double)m->absCnt) - 10.0;
    int start = (int)floor((rel - HIST_MIN) / HIST_STEP - 0.5) + 1;   /* Bins mit Mitte > rel */
    if (start < 0) start = 0;
    double sum = 0; uint64_t cnt = 0;
    for (int i = start; i < HIST_BINS; i++) {
        uint32_t c = m->hist[i];
        if (c) { sum += c * m->binEnergy[i]; cnt += c; }
    }
    m->integrated = cnt ? to_lufs(sum / (double)cnt) : -HUGE_VAL;
}

static void end_of_subblock(Loudness *m)
{
    m->sub[m->subIdx] = m->subAcc;
    m->subIdx = (m->subIdx + 1) % SUB_RING;
    m->subCount++;
    m->subAcc = 0;
    m->subPos = 0;

    if (m->subCount >= 4) {                       /* 400-ms-Block, alle 100 ms */
        double lj = to_lufs(sum_last(m, 4) / (4.0 * m->subLen));
        m->momentary = lj;
        if (lj > HIST_MIN) {                      /* absolutes Gate -70 LUFS */
            int bin = (int)floor((lj - HIST_MIN) / HIST_STEP);
            if (bin >= HIST_BINS) bin = HIST_BINS - 1;
            m->hist[bin]++;
            m->absSum += m->binEnergy[bin];
            m->absCnt++;
            update_integrated(m);
        }
    }
    if (m->subCount >= 30) {                      /* Short-term 3 s */
        m->shortterm = to_lufs(sum_last(m, 30) / (30.0 * m->subLen));
    }
}

void lufs_process(Loudness *m, const float *L, const float *R, int n)
{
    for (int i = 0; i < n; i++) {
        double yl = tdf2(&m->rlb, &m->s[0][2], tdf2(&m->pre, &m->s[0][0], L[i]));
        double yr = tdf2(&m->rlb, &m->s[1][2], tdf2(&m->pre, &m->s[1][0], R[i]));
        m->subAcc += yl * yl + yr * yr;
        if (++m->subPos >= m->subLen) end_of_subblock(m);
    }
    m->seconds += n / m->sr;
    /* Denormale vermeiden */
    for (int c = 0; c < 2; c++)
        for (int k = 0; k < 4; k++)
            if (fabs(m->s[c][k]) < 1e-30) m->s[c][k] = 0;
}

double lufs_integrated(const Loudness *m)       { return m->integrated; }
double lufs_momentary(const Loudness *m)        { return m->momentary; }
double lufs_shortterm(const Loudness *m)        { return m->shortterm; }
double lufs_measured_seconds(const Loudness *m) { return m->seconds; }
