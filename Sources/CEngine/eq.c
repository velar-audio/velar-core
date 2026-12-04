// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * eq.c – parametrischer Equalizer, siehe eq.h
 */
#include "eq.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#define EQ_SUB      32              /* Teilblock: so oft werden gleitende Werte neu ausgelegt */
#define EQ_TAU      0.03            /* Gleitzeit Frequenz / Gain / Q, s */
#define EQ_FADE     512             /* Ein-/Ausblenden eines Bandes, Samples */

static double clampd(double v, double lo, double hi) { return v < lo ? lo : v > hi ? hi : v; }

static int valid_type(int t) { return t >= VC_EQ_PEAK && t <= VC_EQ_NOTCH; }

/* Grenzen, damit jede Eingabe ein stabiles Filter ergibt */
static void sanitize(int *type, double *hz, double *db, double *q, double sr)
{
    if (!valid_type(*type)) *type = VC_EQ_PEAK;
    if (!(sr > 0)) sr = 48000.0;
    *hz = clampd(isfinite(*hz) ? *hz : 1000.0, 5.0, 0.49 * sr);
    *db = clampd(isfinite(*db) ? *db : 0.0, -40.0, 40.0);
    *q  = clampd(isfinite(*q) && *q > 0 ? *q : 0.707, 0.05, 50.0);
}

/* Betragsquadrat des analogen Vorbilds (RBJ-Prototypen) bei W = f / f0 */
static double analog_mag2(int type, double W, double A, double q)
{
    const double W2 = W * W, d = 1.0 - W2;
    switch (type) {
    case VC_EQ_LOWSHELF: {
        const double sa = sqrt(A) * W / q;
        const double n = (A - W2) * (A - W2) + sa * sa, m = (1.0 - A * W2) * (1.0 - A * W2) + sa * sa;
        return A * A * n / m; }
    case VC_EQ_HIGHSHELF: {
        const double sa = sqrt(A) * W / q;
        const double n = (1.0 - A * W2) * (1.0 - A * W2) + sa * sa, m = (A - W2) * (A - W2) + sa * sa;
        return A * A * n / m; }
    case VC_EQ_HIGHPASS: return W2 * W2 / (d * d + W2 / (q * q));
    case VC_EQ_LOWPASS:  return 1.0 / (d * d + W2 / (q * q));
    case VC_EQ_NOTCH:    return d * d / (d * d + W2 / (q * q));
    default: {           /* Glocke */
        const double n = d * d + W2 * A * A / (q * q), m = d * d + W2 / (A * A * q * q);
        return n / m; }
    }
}

/* An das analoge Vorbild angepasste Biquads (nach M. Vicanek, „Matched Second Order Digital Filters“):
 * Pole exakt abgebildet (z = e^{sT}), Zähler so gewählt, dass der Betrag bei 0 Hz, bei Nyquist und bei f0
 * genau dem analogen Filter entspricht. Anders als die bilineare Transformation staucht das Glocken und
 * Kuhschwänze nahe Nyquist nicht zusammen – ohne Oversampling und ohne Latenz.
 * Rückgabe 0: Pol über Nyquist (z. B. Höhen-Kuhschwanz mit viel Anhebung nahe fs/2) → bilinear auslegen. */
static int design_matched(int type, double hz, double db, double q, double sr, double c[5])
{
    const double A = pow(10.0, db / 40.0);
    const double w0 = 2.0 * M_PI * hz / sr;
    double wp = w0, zeta = 1.0 / (2.0 * q);                    /* Pol: Eigenfrequenz und Dämpfung */
    if (type == VC_EQ_PEAK) zeta = 1.0 / (2.0 * A * q);
    else if (type == VC_EQ_LOWSHELF) wp = w0 / sqrt(A);
    else if (type == VC_EQ_HIGHSHELF) wp = w0 * sqrt(A);
    if (wp > 0.95 * M_PI) return 0;

    double a1, a2;
    const double e = exp(-zeta * wp);
    if (zeta < 1.0) a1 = -2.0 * e * cos(wp * sqrt(1.0 - zeta * zeta));
    else            a1 = -2.0 * e * cosh(wp * sqrt(zeta * zeta - 1.0));
    a2 = e * e;

    if (type == VC_EQ_NOTCH) {
        /* Kerbe: Nullstellen exakt auf dem Einheitskreis bei f0 (volle Tiefe), Pegel bei 0 Hz = 1 */
        const double cz = cos(w0), g = (1.0 + a1 + a2) / (2.0 - 2.0 * cz);
        c[0] = g; c[1] = -2.0 * cz * g; c[2] = g; c[3] = a1; c[4] = a2;
        return isfinite(g);
    }

    /* |P(e^jw)|² = P0·φ0 + P1·φ1 + P2·φ2  mit φ1 = sin²(w/2), φ0 = 1 − φ1, φ2 = 4·φ0·φ1 */
    const double A0 = (1.0 + a1 + a2) * (1.0 + a1 + a2), A1 = (1.0 - a1 + a2) * (1.0 - a1 + a2), A2 = -4.0 * a2;
    const double s1m = sin(w0 / 2.0), f1 = s1m * s1m, f0 = 1.0 - f1, f2 = 4.0 * f0 * f1;
    if (type == VC_EQ_HIGHPASS) {
        /* Hochpass: doppelte Nullstelle bei 0 Hz (exakt 12 dB/Okt im Sperrbereich), Pegel bei f0 wie analog */
        const double g = sqrt(analog_mag2(type, 1.0, A, q) * (A0 * f0 + A1 * f1 + A2 * f2)) / (4.0 * f1);
        c[0] = g; c[1] = -2.0 * g; c[2] = g; c[3] = a1; c[4] = a2;
        return isfinite(g) && g > 0;
    }
    const double B0 = A0 * analog_mag2(type, 0.0, A, q);
    const double B1 = A1 * analog_mag2(type, M_PI / w0, A, q);
    const double den = A0 * f0 + A1 * f1 + A2 * f2;
    if (f2 < 1e-12) return 0;
    const double B2 = (analog_mag2(type, 1.0, A, q) * den - B0 * f0 - B1 * f1) / f2;

    /* Zähler aus den Betragskoeffizienten (minimalphasig) */
    const double r0 = sqrt(B0 > 0 ? B0 : 0), r1 = sqrt(B1 > 0 ? B1 : 0);
    const double W = 0.5 * (r0 + r1);
    double disc = W * W + B2;
    if (disc < 0) disc = 0;                                     /* nicht exakt erreichbar: Doppelnullstelle */
    const double b0 = 0.5 * (W + sqrt(disc));
    if (!(b0 > 0)) return 0;
    const double b1 = 0.5 * (r0 - r1), b2 = W - b0;
    c[0] = b0; c[1] = b1; c[2] = b2; c[3] = a1; c[4] = a2;
    for (int i = 0; i < 5; i++) if (!isfinite(c[i])) return 0;
    return 1;
}

/* RBJ Audio EQ Cookbook (bilinear), normiert auf a0 = 1: c = b0, b1, b2, a1, a2 */
static void design_rbj(int type, double hz, double db, double q, double sr, double c[5])
{
    const double w0 = 2.0 * M_PI * hz / sr;
    const double cs = cos(w0), sn = sin(w0);
    const double alpha = sn / (2.0 * q);
    const double A = pow(10.0, db / 40.0);
    double b0, b1, b2, a0, a1, a2;
    switch (type) {
    case VC_EQ_LOWSHELF: {
        const double s = 2.0 * sqrt(A) * alpha;
        b0 = A * ((A + 1) - (A - 1) * cs + s);
        b1 = 2 * A * ((A - 1) - (A + 1) * cs);
        b2 = A * ((A + 1) - (A - 1) * cs - s);
        a0 = (A + 1) + (A - 1) * cs + s;
        a1 = -2 * ((A - 1) + (A + 1) * cs);
        a2 = (A + 1) + (A - 1) * cs - s;
        break; }
    case VC_EQ_HIGHSHELF: {
        const double s = 2.0 * sqrt(A) * alpha;
        b0 = A * ((A + 1) + (A - 1) * cs + s);
        b1 = -2 * A * ((A - 1) + (A + 1) * cs);
        b2 = A * ((A + 1) + (A - 1) * cs - s);
        a0 = (A + 1) - (A - 1) * cs + s;
        a1 = 2 * ((A - 1) - (A + 1) * cs);
        a2 = (A + 1) - (A - 1) * cs - s;
        break; }
    case VC_EQ_HIGHPASS:
        b0 = (1 + cs) / 2; b1 = -(1 + cs); b2 = (1 + cs) / 2;
        a0 = 1 + alpha; a1 = -2 * cs; a2 = 1 - alpha;
        break;
    case VC_EQ_LOWPASS:
        b0 = (1 - cs) / 2; b1 = 1 - cs; b2 = (1 - cs) / 2;
        a0 = 1 + alpha; a1 = -2 * cs; a2 = 1 - alpha;
        break;
    case VC_EQ_NOTCH:
        b0 = 1; b1 = -2 * cs; b2 = 1;
        a0 = 1 + alpha; a1 = -2 * cs; a2 = 1 - alpha;
        break;
    default: /* VC_EQ_PEAK */
        b0 = 1 + alpha * A; b1 = -2 * cs; b2 = 1 - alpha * A;
        a0 = 1 + alpha / A; a1 = -2 * cs; a2 = 1 - alpha / A;
        break;
    }
    c[0] = b0 / a0; c[1] = b1 / a0; c[2] = b2 / a0; c[3] = a1 / a0; c[4] = a2 / a0;
}

static void design(int type, double hz, double db, double q, double sr, double c[5])
{
    sanitize(&type, &hz, &db, &q, sr);
    if (!design_matched(type, hz, db, q, sr, c)) design_rbj(type, hz, db, q, sr, c);
}

void eq_design_rbj(int type, double hz, double db, double q, double sr, double c[5])
{
    sanitize(&type, &hz, &db, &q, sr);
    design_rbj(type, hz, db, q, sr, c);
}

double eq_analog_db(int type, double hz, double db, double q, double f)
{
    if (!(hz > 0) || !(q > 0)) return 0;
    return 10.0 * log10(analog_mag2(type, f / hz, pow(10.0, db / 40.0), q) + 1e-300);
}

void eq_band_response(int type, double hz, double db, double q, double sr, double f, double *re, double *im)
{
    double c[5];
    design(type, hz, db, q, sr, c);
    const double w = 2.0 * M_PI * f / (sr > 0 ? sr : 48000.0);
    const double c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);
    /* (b0 + b1 z^-1 + b2 z^-2) / (1 + a1 z^-1 + a2 z^-2),  z^-k = cos(kw) - j sin(kw) */
    const double nr = c[0] + c[1] * c1 + c[2] * c2, ni = -(c[1] * s1 + c[2] * s2);
    const double dr = 1.0 + c[3] * c1 + c[4] * c2,  di = -(c[3] * s1 + c[4] * s2);
    const double den = dr * dr + di * di;
    if (den < 1e-300) { *re = 0; *im = 0; return; }
    *re = (nr * dr + ni * di) / den;
    *im = (ni * dr - nr * di) / den;
}

void vc_eq_response(const VCEqBand *b, double sampleRate, double freq, double *re, double *im)
{
    if (!b || !b->enabled) { *re = 1; *im = 0; return; }
    eq_band_response(b->type, b->freqHz, b->gainDb, b->q, sampleRate, freq, re, im);
}

EqBank *eq_create(int channels)
{
    EqBank *e = calloc(1, sizeof *e);
    if (!e) return NULL;
    e->channels = channels == 1 ? 1 : 2;
    for (int c = 0; c < 2; c++) {
        atomic_store(&e->preamp[c], 1.0f);
        for (int b = 0; b < VC_EQ_MAX_BANDS; b++) {
            atomic_store(&e->tgt[c][b].type, VC_EQ_PEAK);
            atomic_store(&e->tgt[c][b].on, 0);
            atomic_store(&e->tgt[c][b].hz, 1000.0f);
            atomic_store(&e->tgt[c][b].db, 0.0f);
            atomic_store(&e->tgt[c][b].q, 0.707f);
        }
    }
    return e;
}

void eq_free(EqBank *e) { free(e); }

void eq_set(EqBank *e, int ch, const VCEqBand *bands, int count)
{
    if (!e || ch < 0 || ch > 1) return;
    if (count < 0 || !bands) count = 0;
    for (int b = 0; b < VC_EQ_MAX_BANDS; b++) {
        EqTarget *t = &e->tgt[ch][b];
        if (b < count) {
            const VCEqBand *s = &bands[b];
            /* erst die Werte, zuletzt Typ und Ein: der Audio-Thread sieht nie ein halb gesetztes Band an */
            atomic_store(&t->hz, s->freqHz);
            atomic_store(&t->db, s->gainDb);
            atomic_store(&t->q, s->q);
            atomic_store(&t->type, valid_type(s->type) ? s->type : VC_EQ_PEAK);
            atomic_store(&t->on, s->enabled ? 1 : 0);
        } else {
            atomic_store(&t->on, 0);
        }
    }
}

void eq_set_preamp(EqBank *e, int ch, float db)
{
    if (!e || ch < 0 || ch > 1) return;
    if (!isfinite(db)) db = 0.0f;
    db = db < -40.0f ? -40.0f : db > 24.0f ? 24.0f : db;
    atomic_store(&e->preamp[ch], powf(10.0f, db / 20.0f));
}

static inline float ramp(float v, float target, float step)
{
    if (v < target) { v += step; if (v > target) v = target; }
    else if (v > target) { v -= step; if (v < target) v = target; }
    return v;
}

/* gleitet cur → target; multiplikativ (Frequenz, Q) oder linear (dB) */
static inline double glide_mul(double cur, double target, double k)
{
    if (!(cur > 0) || !(target > 0)) return target;
    double v = cur * pow(target / cur, k);
    return fabs(v / target - 1.0) < 1e-5 ? target : v;
}
static inline double glide_lin(double cur, double target, double k)
{
    double v = cur + (target - cur) * k;
    return fabs(v - target) < 1e-4 ? target : v;
}

static void load_target(const EqTarget *t, int *type, int *on, double *hz, double *db, double *q, double sr)
{
    *on   = atomic_load_explicit(&t->on, memory_order_relaxed);
    *type = atomic_load_explicit(&t->type, memory_order_relaxed);
    *hz   = atomic_load_explicit(&t->hz, memory_order_relaxed);
    *db   = atomic_load_explicit(&t->db, memory_order_relaxed);
    *q    = atomic_load_explicit(&t->q, memory_order_relaxed);
    sanitize(type, hz, db, q, sr);
}

static void band_adopt(EqBandState *s, int type, double hz, double db, double q)
{
    s->type = type; s->hz = hz; s->db = db; s->q = q;
    s->z1 = s->z2 = 0.0;
    s->switching = 0;
    s->dSr = 0.0;                                  /* neu auslegen */
}

static void band_design(EqBandState *s, double sr)
{
    if (s->dSr == sr && s->dHz == s->hz && s->dDb == s->db && s->dQ == s->q) return;
    double c[5];
    design(s->type, s->hz, s->db, s->q, sr, c);
    s->b0 = c[0]; s->b1 = c[1]; s->b2 = c[2]; s->a1 = c[3]; s->a2 = c[4];
    s->dHz = s->hz; s->dDb = s->db; s->dQ = s->q; s->dSr = sr;
}

void eq_process(EqBank *e, int ch, const float *x, float *y, int n, double sr)
{
    if (y != x) memcpy(y, x, sizeof(float) * (size_t)(n > 0 ? n : 0));
    if (!e || n <= 0 || ch < 0 || ch >= e->channels) return;
    if (!(sr > 0)) sr = 48000.0;

    /* Ein neues EQ übernimmt seine Zielwerte sofort (es wird ohnehin übergeblendet) */
    if (!e->started[ch]) {
        e->pre[ch] = atomic_load(&e->preamp[ch]);
        for (int b = 0; b < VC_EQ_MAX_BANDS; b++) {
            EqBandState *s = &e->st[ch][b];
            int type, on; double hz, db, q;
            load_target(&e->tgt[ch][b], &type, &on, &hz, &db, &q, sr);
            band_adopt(s, type, hz, db, q);
            s->mix = on ? 1.0f : 0.0f;
        }
        e->started[ch] = 1;
    }

    /* Vorverstärker (gleitend, ~10 ms) */
    const float pt = atomic_load_explicit(&e->preamp[ch], memory_order_relaxed);
    float pre = e->pre[ch];
    if (pre != pt || pt != 1.0f) {
        for (int i = 0; i < n; i++) { pre += (pt - pre) * 0.002f; y[i] *= pre; }
        if (fabsf(pre - pt) < 1e-4f * pt) pre = pt;          /* float-Gleiten bleibt sonst kurz vor dem Ziel stehen */
        e->pre[ch] = pre;
    }

    const double k = 1.0 - exp(-(double)EQ_SUB / (EQ_TAU * sr));
    const float step = 1.0f / EQ_FADE;
    for (int b = 0; b < VC_EQ_MAX_BANDS; b++) {
        EqBandState *s = &e->st[ch][b];
        int type, on; double hz, db, q;
        load_target(&e->tgt[ch][b], &type, &on, &hz, &db, &q, sr);

        if (s->mix <= 0.0f) {
            /* ausgeblendet: Typ und Werte direkt übernehmen (kein Gleiten aus alten Werten) */
            if (!on) { band_adopt(s, type, hz, db, q); continue; }      /* bleibt aus: nichts zu rechnen */
            if (s->switching || s->type != type || s->hz != hz || s->db != db || s->q != q)
                band_adopt(s, type, hz, db, q);
        } else if (type != s->type) {
            s->switching = 1;                                         /* erst ausblenden, dann wechseln */
        }
        const float mixTarget = (on && !s->switching) ? 1.0f : 0.0f;

        for (int i0 = 0; i0 < n; i0 += EQ_SUB) {
            const int m = n - i0 < EQ_SUB ? n - i0 : EQ_SUB;
            if (!s->switching) {
                s->hz = glide_mul(s->hz, hz, k);
                s->q  = glide_mul(s->q, q, k);
                s->db = glide_lin(s->db, db, k);
            }
            band_design(s, sr);
            const double b0 = s->b0, b1 = s->b1, b2 = s->b2, a1 = s->a1, a2 = s->a2;
            double z1 = s->z1, z2 = s->z2;
            float mix = s->mix;
            for (int i = i0; i < i0 + m; i++) {
                mix = ramp(mix, mixTarget, step);
                const double v = y[i];
                const double o = b0 * v + z1;
                z1 = b1 * v - a1 * o + z2;
                z2 = b2 * v - a2 * o;
                y[i] = (float)(v + (o - v) * mix);
            }
            s->z1 = fabs(z1) < 1e-30 ? 0.0 : z1;                  /* Denormale vermeiden */
            s->z2 = fabs(z2) < 1e-30 ? 0.0 : z2;
            s->mix = mix;
        }
    }
}
