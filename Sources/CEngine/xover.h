// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * xover.h – Frequenzweichen-Filter (Hoch-/Tiefpass) als Kaskaden aus Biquads bzw. Gliedern 1. Ordnung.
 * Rechnet in double (stabil auch bei 20 Hz / 192 kHz).
 *
 * Typen (vcengine.h: VC_XO_*):
 *   Butterworth 6 / 12 / 18 / 24 dB/Okt  (am Trennpunkt −3 dB)
 *   Linkwitz-Riley 12 / 24 / 48 dB/Okt   (am Trennpunkt −6 dB; Hoch- + Tiefpass summieren sich flach,
 *                                          bei LR12 mit invertierter Polarität eines Zweigs)
 */
#ifndef XOVER_H
#define XOVER_H

#define XO_MAX_SECT 4

typedef struct { double b0, b1, b2, a1, a2; } XOSect;
typedef struct { double z1, z2; } XOState;
typedef struct {
    int    type, highpass, n;          /* n = Anzahl Glieder */
    double hz, sr;
    XOSect s[XO_MAX_SECT];
} XOFilter;

/* type 0 = aus (Durchgang) */
void xo_design(XOFilter *f, int type, int highpass, double hz, double sr);
/* komplexer Frequenzgang bei f (für Tests und Anzeige) */
void xo_response(const XOFilter *f, double freq, double *re, double *im);

static inline double xo_run(const XOFilter *f, XOState *st, double x)
{
    for (int i = 0; i < f->n; i++) {
        const XOSect *c = &f->s[i];
        XOState *z = &st[i];
        double y = c->b0 * x + z->z1;
        z->z1 = c->b1 * x - c->a1 * y + z->z2;
        z->z2 = c->b2 * x - c->a2 * y;
        x = y;
    }
    return x;
}

#endif
