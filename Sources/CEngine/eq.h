// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * eq.h – parametrischer Equalizer (Biquads, an das analoge Vorbild angepasst, Rechnung in double).
 *
 * Alternative zur Faltung: keine Latenz, unabhängig von der Sample-Rate (wird mit der Rate der
 * Engine ausgelegt). Alle Werte lassen sich live verstellen: Frequenz, Gain und Q gleiten
 * (τ ≈ 30 ms), Ein/Aus und Typwechsel werden je Band kurz aus- und wieder eingeblendet.
 */
#ifndef EQ_H
#define EQ_H

#include "vcengine.h"
#include <stdatomic.h>

typedef struct {                    /* Ziel: Steuerthread schreibt, Audio-Thread liest */
    atomic_int    type, on;
    _Atomic float hz, db, q;
} EqTarget;

typedef struct {                    /* nur Audio-Thread */
    int    type;                    /* laufender Typ */
    int    switching;               /* Typwechsel: erst ausblenden */
    double hz, db, q;               /* aktuelle (gleitende) Werte */
    double dHz, dDb, dQ, dSr;       /* zuletzt ausgelegt */
    double b0, b1, b2, a1, a2;
    double z1, z2;
    float  mix;                     /* 0 … 1: Band ein-/ausblenden */
} EqBandState;

typedef struct {
    int           channels;                         /* 1 (Lautsprecher) oder 2 (Stereo) */
    EqTarget      tgt[2][VC_EQ_MAX_BANDS];
    _Atomic float preamp[2];                        /* linear */
    EqBandState   st[2][VC_EQ_MAX_BANDS];
    float         pre[2];                           /* aktueller Vorverstärker (gleitend) */
    int           started[2];
} EqBank;

EqBank *eq_create(int channels);
void    eq_free(EqBank *e);
/* Steuerthread: Bänder eines Kanals setzen (mehr als VC_EQ_MAX_BANDS werden ignoriert,
 * nicht übergebene Bänder sind aus) */
void    eq_set(EqBank *e, int ch, const VCEqBand *bands, int count);
void    eq_set_preamp(EqBank *e, int ch, float db);
/* Audio-Thread: x → y (x == y erlaubt) */
void    eq_process(EqBank *e, int ch, const float *x, float *y, int n, double sr);
/* Für Tests: bilineare RBJ-Auslegung (Vergleich) und Betrag des analogen Vorbilds in dB */
void    eq_design_rbj(int type, double hz, double db, double q, double sr, double c[5]);
double  eq_analog_db(int type, double hz, double db, double q, double f);
/* Auslegung eines Bandes: komplexer Frequenzgang bei f (Anzeige, Tests) */
void    eq_band_response(int type, double hz, double db, double q, double sr, double f, double *re, double *im);

#endif
