// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * xover.c – siehe xover.h
 * Biquads nach RBJ (bilineare Transformation mit Vorverzerrung: Betrag am Trennpunkt exakt wie analog).
 */
#include "xover.h"
#include "vcengine.h"
#include <math.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

/* Reihenfolge wie VC_XO_* in vcengine.h */
enum { XO_OFF, XO_BW6, XO_BW12, XO_LR12, XO_BW18, XO_BW24, XO_LR24, XO_LR48, XO_COUNT };

static void first_order(XOSect *c, int hp, double hz, double sr)
{
    double K = tan(M_PI * hz / sr), n = 1.0 / (K + 1.0);
    if (hp) { c->b0 = n;     c->b1 = -n; }
    else    { c->b0 = K * n; c->b1 = K * n; }
    c->b2 = 0.0; c->a1 = (K - 1.0) * n; c->a2 = 0.0;
}

static void second_order(XOSect *c, int hp, double hz, double sr, double Q)
{
    double w = 2.0 * M_PI * hz / sr, cs = cos(w), alpha = sin(w) / (2.0 * Q), a0 = 1.0 + alpha;
    if (hp) { c->b0 = (1.0 + cs) / 2.0 / a0; c->b1 = -(1.0 + cs) / a0; c->b2 = c->b0; }
    else    { c->b0 = (1.0 - cs) / 2.0 / a0; c->b1 =  (1.0 - cs) / a0; c->b2 = c->b0; }
    c->a1 = -2.0 * cs / a0;
    c->a2 = (1.0 - alpha) / a0;
}

void xo_design(XOFilter *f, int type, int highpass, double hz, double sr)
{
    memset(f, 0, sizeof *f);
    if (type <= XO_OFF || type >= XO_COUNT || !(sr > 0)) { f->type = XO_OFF; return; }
    if (hz > sr * 0.45) hz = sr * 0.45;
    if (hz < 5.0) hz = 5.0;
    f->type = type; f->highpass = highpass; f->hz = hz; f->sr = sr;
    const double q4a = 0.54119610014619698, q4b = 1.3065629648763766, q2 = 0.70710678118654752;
    switch (type) {
    case XO_BW6:  first_order(&f->s[0], highpass, hz, sr); f->n = 1; break;
    case XO_BW12: second_order(&f->s[0], highpass, hz, sr, q2); f->n = 1; break;
    case XO_LR12: first_order(&f->s[0], highpass, hz, sr); first_order(&f->s[1], highpass, hz, sr); f->n = 2; break;
    case XO_BW18: first_order(&f->s[0], highpass, hz, sr); second_order(&f->s[1], highpass, hz, sr, 1.0); f->n = 2; break;
    case XO_BW24: second_order(&f->s[0], highpass, hz, sr, q4a); second_order(&f->s[1], highpass, hz, sr, q4b); f->n = 2; break;
    case XO_LR24: second_order(&f->s[0], highpass, hz, sr, q2); second_order(&f->s[1], highpass, hz, sr, q2); f->n = 2; break;
    case XO_LR48:
        second_order(&f->s[0], highpass, hz, sr, q4a); second_order(&f->s[1], highpass, hz, sr, q4b);
        second_order(&f->s[2], highpass, hz, sr, q4a); second_order(&f->s[3], highpass, hz, sr, q4b);
        f->n = 4; break;
    }
}

void xo_response(const XOFilter *f, double freq, double *re, double *im)
{
    double hr = 1.0, hi = 0.0;
    if (f->type != XO_OFF) {
        double w = 2.0 * M_PI * freq / f->sr;
        double c1 = cos(w), s1 = -sin(w), c2 = cos(2 * w), s2 = -sin(2 * w);   /* z^-1, z^-2 */
        for (int i = 0; i < f->n; i++) {
            const XOSect *c = &f->s[i];
            double nr = c->b0 + c->b1 * c1 + c->b2 * c2, ni = c->b1 * s1 + c->b2 * s2;
            double dr = 1.0 + c->a1 * c1 + c->a2 * c2, di = c->a1 * s1 + c->a2 * s2;
            double d = dr * dr + di * di;
            double qr = (nr * dr + ni * di) / d, qi = (ni * dr - nr * di) / d;
            double tr = hr * qr - hi * qi;
            hi = hr * qi + hi * qr; hr = tr;
        }
    }
    *re = hr; *im = hi;
}

void vc_crossover_response(int type, int highpass, double hz, double sampleRate, double freq, double *re, double *im)
{
    XOFilter f;
    xo_design(&f, type, highpass, hz, sampleRate);
    xo_response(&f, freq, re, im);
}
