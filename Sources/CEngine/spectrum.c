// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * spectrum.c – Spektrumanalyse für das Analyzer-Fenster (läuft im UI-Thread, nicht im Audio-Thread)
 *
 * - Hann-Fenster, Real-FFT über eine komplexe FFT halber Länge
 * - Kalibrierung: ein Sinus mit Spitzenwert A zeigt 20·log10(A) dBFS (0,5 → −6,02 dBFS)
 * - zeitliche Mittelung der Leistung je Bin: schnell / mittel / langsam (exponentiell) oder
 *   Langzeitmittel seit dem letzten Reset (energiegleich)
 * - Anzeige auf logarithmisch verteilten Punkten; ohne Glättung bleibt die Spitze im Band erhalten,
 *   mit Glättung wird die Leistung über 1/12, 1/6 oder 1/3 Oktave gemittelt
 * - Neigung (Tilt) in dB/Oktave um 1 kHz, Peak-Hold je Anzeigepunkt
 * - Capture: der angezeigte Verlauf wird während der Aufnahme energiegleich über die Zeit gemittelt
 *   und nach dem Stopp als Umriss gehalten
 */
#include "vcengine.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#define SPEC_MIN_N 1024
#define SPEC_MAX_N 32768
#define FLOOR_DB  (-200.0f)

struct VCSpectrum {
    VCSpectrumConfig cfg;
    int     N, M;          /* FFT-Größe, M = N/2 */
    float  *hist;          /* Ring der letzten N Samples (nach Kanalwahl) */
    int     histPos;       /* nächste Schreibposition = ältestes Sample */
    long    filled;
    long    newSamples;    /* seit der letzten Auswertung */
    float  *win;
    double  scale;         /* 2 / Σw */
    float  *z;             /* M komplex */
    float  *tw;            /* M/2 komplexe Twiddles der M-FFT */
    int    *rev;
    float  *twN;           /* cos/sin(2πk/N), k < M */
    double *avg;           /* gemittelte Leistung, M+1 */
    double *cum;           /* Präfixsummen, M+2 */
    double  avgTime;
    int     hasAvg;
    float  *peak;
    int     peakN;
    float   peakFmin, peakFmax;
    double *cap;           /* Capture: Σ Leistung · Zeit je Anzeigepunkt */
    int     capN;
    double  capTime;
    int     capturing;
};

static int is_pow2(int x) { return x > 0 && (x & (x - 1)) == 0; }

static void free_buffers(VCSpectrum *s)
{
    free(s->hist); free(s->win); free(s->z); free(s->tw); free(s->rev); free(s->twN);
    free(s->avg); free(s->cum);
    s->hist = s->win = s->z = s->tw = s->twN = NULL; s->rev = NULL; s->avg = s->cum = NULL;
}

static int alloc_buffers(VCSpectrum *s, int N)
{
    free_buffers(s);
    int M = N / 2;
    s->N = N; s->M = M;
    s->hist = calloc((size_t)N, sizeof(float));
    s->win  = malloc(sizeof(float) * (size_t)N);
    s->z    = malloc(sizeof(float) * 2 * (size_t)M);
    s->tw   = malloc(sizeof(float) * (size_t)M);            /* M/2 komplex */
    s->rev  = malloc(sizeof(int) * (size_t)M);
    s->twN  = malloc(sizeof(float) * 2 * (size_t)M);
    s->avg  = calloc((size_t)M + 1, sizeof(double));
    s->cum  = calloc((size_t)M + 2, sizeof(double));
    if (!s->hist || !s->win || !s->z || !s->tw || !s->rev || !s->twN || !s->avg || !s->cum) {
        free_buffers(s); s->N = s->M = 0; return -1;
    }
    double sum = 0.0;
    for (int j = 0; j < N; j++) {                           /* periodisches Hann-Fenster, Σw = N/2 */
        s->win[j] = (float)(0.5 - 0.5 * cos(2.0 * M_PI * j / N));
        sum += s->win[j];
    }
    s->scale = 2.0 / sum;
    for (int k = 0; k < M / 2; k++) {
        double a = 2.0 * M_PI * k / M;
        s->tw[2 * k] = (float)cos(a); s->tw[2 * k + 1] = (float)sin(a);
    }
    int bits = 0; while ((1 << bits) < M) bits++;
    for (int i = 0; i < M; i++) {
        int r = 0;
        for (int b = 0; b < bits; b++) if (i & (1 << b)) r |= 1 << (bits - 1 - b);
        s->rev[i] = r;
    }
    for (int k = 0; k < M; k++) {
        double a = 2.0 * M_PI * k / N;
        s->twN[2 * k] = (float)cos(a); s->twN[2 * k + 1] = (float)sin(a);
    }
    return 0;
}

/* In-place Radix-2-FFT (vorwärts) auf M interleaved komplexen Werten */
static void fft_fwd(float *d, int n, const float *tw, const int *rev)
{
    for (int i = 0; i < n; i++) {
        int j = rev[i];
        if (i < j) {
            float tr = d[2*i], ti = d[2*i+1];
            d[2*i] = d[2*j]; d[2*i+1] = d[2*j+1];
            d[2*j] = tr;     d[2*j+1] = ti;
        }
    }
    for (int len = 2; len <= n; len <<= 1) {
        int half = len >> 1, step = n / len;
        for (int i = 0; i < n; i += len) {
            for (int k = 0; k < half; k++) {
                float wr = tw[2*(k*step)], wi = -tw[2*(k*step)+1];
                float *a = d + 2*(i+k), *b = d + 2*(i+k+half);
                float br = b[0]*wr - b[1]*wi, bi = b[0]*wi + b[1]*wr;
                b[0] = a[0] - br; b[1] = a[1] - bi;
                a[0] += br;       a[1] += bi;
            }
        }
    }
}

/* |X[k]|² (kalibriert) des gefensterten, reellen Blocks x (N Samples) für k = 0..M → out */
static void real_power(VCSpectrum *s, double *out)
{
    const int M = s->M;
    fft_fwd(s->z, M, s->tw, s->rev);
    const double sc2 = s->scale * s->scale;
    for (int k = 0; k <= M; k++) {
        int k1 = k % M, k2 = (M - k) % M;
        double zr = s->z[2*k1], zi = s->z[2*k1+1];
        double cr = s->z[2*k2], ci = -s->z[2*k2+1];               /* conj(Z[M−k]) */
        double er = 0.5 * (zr + cr), ei = 0.5 * (zi + ci);         /* gerade Samples */
        double ar = zr - cr, ai = zi - ci;
        double orr = 0.5 * ai, oi = -0.5 * ar;                     /* ungerade: −i·(Z−Zc)/2 */
        double xr, xi;
        if (k < M) {
            double c = s->twN[2*k], sn = s->twN[2*k+1];            /* W^k = c − i·sn */
            xr = er + c * orr + sn * oi;
            xi = ei + c * oi - sn * orr;
        } else {                                                   /* k = M: W^M = −1 */
            xr = er - orr; xi = ei - oi;
        }
        out[k] = (xr * xr + xi * xi) * sc2;
    }
}

VCSpectrum *vc_spectrum_create(void)
{
    VCSpectrum *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->cfg.fftSize = 8192; s->cfg.sampleRate = 48000.0;
    if (alloc_buffers(s, 8192)) { free(s); return NULL; }
    return s;
}

void vc_spectrum_destroy(VCSpectrum *s)
{
    if (!s) return;
    free_buffers(s); free(s->peak); free(s->cap); free(s);
}

static void clear_peak(VCSpectrum *s)
{
    if (s->peak) for (int i = 0; i < s->peakN; i++) s->peak[i] = FLOOR_DB;
}

void vc_spectrum_reset(VCSpectrum *s, int peakOnly)
{
    if (!s) return;
    if (!peakOnly) { s->hasAvg = 0; s->avgTime = 0.0; }
    clear_peak(s);
}

int vc_spectrum_configure(VCSpectrum *s, const VCSpectrumConfig *c)
{
    if (!s || !c) return 0;
    VCSpectrumConfig n = *c;
    if (!is_pow2(n.fftSize) || n.fftSize < SPEC_MIN_N || n.fftSize > SPEC_MAX_N) n.fftSize = 8192;
    if (n.channel < 0 || n.channel > 3) n.channel = 0;
    if (n.speed < 0 || n.speed > 3) n.speed = 1;
    if (n.smoothing < 0 || n.smoothing > 3) n.smoothing = 0;
    if (!(n.sampleRate > 1000.0)) n.sampleRate = 48000.0;

    const VCSpectrumConfig o = s->cfg;
    int reset = 0;
    if (n.fftSize != s->N) {
        if (alloc_buffers(s, n.fftSize)) { alloc_buffers(s, o.fftSize); return 0; }
        reset = 1;
    }
    if (reset || n.channel != o.channel || fabs(n.sampleRate - o.sampleRate) > 0.5) {
        memset(s->hist, 0, sizeof(float) * (size_t)s->N);
        s->histPos = 0; s->filled = 0; s->newSamples = 0;
        s->hasAvg = 0; s->avgTime = 0.0;
        reset = 1;
    }
    if (n.speed == 3 && o.speed != 3) { s->hasAvg = 0; s->avgTime = 0.0; reset = 1; }  /* Langzeitmittel startet neu */
    if (reset || n.smoothing != o.smoothing || n.tiltDbPerOct != o.tiltDbPerOct) clear_peak(s);
    s->cfg = n;
    return reset;
}

void vc_spectrum_push(VCSpectrum *s, const float *lr, int frames)
{
    if (!s || !lr || frames <= 0 || !s->N) return;
    const int N = s->N, ch = s->cfg.channel;
    int pos = s->histPos;
    for (int i = 0; i < frames; i++) {
        float l = lr[2*i], r = lr[2*i+1];
        float x = ch == 1 ? l : ch == 2 ? r : ch == 3 ? 0.5f * (l - r) : 0.5f * (l + r);
        s->hist[pos] = x;
        if (++pos == N) pos = 0;
    }
    s->histPos = pos;
    s->filled = s->filled + frames > N ? N : s->filled + frames;
    s->newSamples += frames;
    if (s->newSamples > 100L * N) s->newSamples = 100L * N;
}

/* mittlere Leistung über das Frequenzintervall [a, b] in Bin-Einheiten (Bin j deckt [j−½, j+½) ab) */
static double band_mean(const VCSpectrum *s, double a, double b)
{
    const int M = s->M;
    double lo = -0.5, hi = M + 0.5 - 1e-9;
    if (a < lo) a = lo;
    if (b > hi) b = hi;
    if (b <= a) return 0.0;
    double F[2], x[2] = { a, b };
    for (int t = 0; t < 2; t++) {
        int j = (int)floor(x[t] + 0.5);
        if (j < 0) j = 0;
        if (j > M) j = M;
        F[t] = s->cum[j] + (x[t] + 0.5 - j) * s->avg[j];
    }
    return (F[1] - F[0]) / (b - a);
}

static double interp(const VCSpectrum *s, double c)
{
    int k0 = (int)floor(c);
    if (k0 < 0) return s->avg[0];
    if (k0 >= s->M) return s->avg[s->M];
    double t = c - k0;
    return s->avg[k0] * (1.0 - t) + s->avg[k0 + 1] * t;
}

int vc_spectrum_curve(VCSpectrum *s, float fMin, float fMax, int points, float *outDb, float *outPeakDb)
{
    if (!s || !outDb || points < 2 || !(fMin > 0) || !(fMax > fMin) || !s->N) return 0;
    const int N = s->N, M = s->M;
    const double sr = s->cfg.sampleRate;
    int updated = 0;
    double dtUpdate = 0.0;

    if (s->newSamples > 0 && s->filled >= N) {
        for (int j = 0; j < M; j++) {                       /* ältestes Sample zuerst, gefenstert */
            int i0 = (s->histPos + 2 * j) % N, i1 = (s->histPos + 2 * j + 1) % N;
            s->z[2*j]   = s->hist[i0] * s->win[2 * j];
            s->z[2*j+1] = s->hist[i1] * s->win[2 * j + 1];
        }
        double *P = s->cum;                                  /* als Zwischenspeicher (M+1 Werte) */
        real_power(s, P);
        const double dt = (double)s->newSamples / sr;
        dtUpdate = dt;
        s->newSamples = 0;
        if (!s->hasAvg) {
            memcpy(s->avg, P, sizeof(double) * (size_t)(M + 1));
            s->avgTime = dt; s->hasAvg = 1;
        } else if (s->cfg.speed == 3) {                      /* Langzeitmittel, energiegleich gewichtet */
            const double w = dt / (s->avgTime + dt);
            for (int k = 0; k <= M; k++) s->avg[k] += (P[k] - s->avg[k]) * w;
            s->avgTime += dt;
        } else {
            static const double tau[3] = { 0.12, 0.5, 2.0 };
            const double a = exp(-dt / tau[s->cfg.speed]);
            for (int k = 0; k <= M; k++) s->avg[k] = a * s->avg[k] + (1.0 - a) * P[k];
            s->avgTime += dt;
        }
        updated = 1;
    }

    if (!s->peak || s->peakN != points || s->peakFmin != fMin || s->peakFmax != fMax) {
        free(s->peak);
        s->peak = malloc(sizeof(float) * (size_t)points);
        s->peakN = s->peak ? points : 0; s->peakFmin = fMin; s->peakFmax = fMax;
        clear_peak(s);
    }
    const int capNow = updated && s->capturing;
    if (capNow && (!s->cap || s->capN != points)) {          /* Anzeigeraster geändert: Aufnahme neu */
        free(s->cap);
        s->cap = calloc((size_t)points, sizeof(double));
        s->capN = s->cap ? points : 0; s->capTime = 0.0;
    }

    if (!s->hasAvg) {
        for (int i = 0; i < points; i++) outDb[i] = FLOOR_DB;
        if (outPeakDb) for (int i = 0; i < points; i++) outPeakDb[i] = s->peak ? s->peak[i] : FLOOR_DB;
        return updated;
    }

    s->cum[0] = 0.0;                                         /* Präfixsummen der gemittelten Leistung */
    for (int k = 0; k <= M; k++) s->cum[k + 1] = s->cum[k] + s->avg[k];

    static const double oct[4] = { 0.0, 1.0 / 12.0, 1.0 / 6.0, 1.0 / 3.0 };
    const double df = sr / N;
    const double ratio = pow((double)fMax / fMin, 1.0 / (points - 1));
    const double halfStep = sqrt(ratio);
    const double halfBand = pow(2.0, oct[s->cfg.smoothing] / 2.0);
    const double tilt = s->cfg.tiltDbPerOct;

    for (int i = 0; i < points; i++) {
        const double f = fMin * pow(ratio, i);
        const double c = f / df;
        double p;
        if (c > M) {
            p = 0.0;                                         /* oberhalb Nyquist */
        } else if (s->cfg.smoothing > 0) {
            double a = f / halfBand / df, b = f * halfBand / df;
            p = (b - a) < 1.0 ? interp(s, c) : band_mean(s, a, b);
        } else {
            int ka = (int)ceil(f / halfStep / df), kb = (int)floor(f * halfStep / df);
            if (kb > M) kb = M;
            if (ka < 0) ka = 0;
            if (kb >= ka) {                                  /* mehrere Bins: Spitze behalten */
                p = 0.0;
                for (int k = ka; k <= kb; k++) if (s->avg[k] > p) p = s->avg[k];
            } else {
                p = interp(s, c);
            }
        }
        double db = p > 1e-30 ? 10.0 * log10(p) : FLOOR_DB;
        if (p > 1e-30) db += tilt * log2(f / 1000.0);
        if (db < FLOOR_DB) db = FLOOR_DB;
        outDb[i] = (float)db;
        if (s->peak && outDb[i] > s->peak[i]) s->peak[i] = outDb[i];
        if (capNow && s->cap && db > FLOOR_DB) s->cap[i] += pow(10.0, db / 10.0) * dtUpdate;
    }
    if (capNow && s->cap) s->capTime += dtUpdate;
    if (outPeakDb) for (int i = 0; i < points; i++) outPeakDb[i] = s->peak ? s->peak[i] : FLOOR_DB;
    return updated;
}

/* ---------- Capture ---------- */

void vc_spectrum_capture_start(VCSpectrum *s)
{
    if (!s) return;
    if (s->cap) memset(s->cap, 0, sizeof(double) * (size_t)s->capN);
    s->capTime = 0.0;
    s->capturing = 1;
}

void vc_spectrum_capture_stop(VCSpectrum *s) { if (s) s->capturing = 0; }

void vc_spectrum_capture_clear(VCSpectrum *s)
{
    if (!s) return;
    s->capturing = 0;
    s->capTime = 0.0;
    if (s->cap) memset(s->cap, 0, sizeof(double) * (size_t)s->capN);
}

int vc_spectrum_capturing(const VCSpectrum *s) { return s ? s->capturing : 0; }

int vc_spectrum_capture_curve(const VCSpectrum *s, int points, float *outDb, double *seconds)
{
    if (seconds) *seconds = s ? s->capTime : 0.0;
    if (!s || !outDb || !s->cap || s->capN != points || s->capTime <= 0.0) return 0;
    for (int i = 0; i < points; i++) {
        double p = s->cap[i] / s->capTime;
        outDb[i] = p > 1e-30 ? (float)(10.0 * log10(p)) : FLOOR_DB;
        if (outDb[i] < FLOOR_DB) outDb[i] = FLOOR_DB;
    }
    return 1;
}
