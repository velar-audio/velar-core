// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* Prüft den Lautheitsangleich von Faltungsfiltern (levelmatch.c): mit Korrektur gleich laut wie ohne. */
#include "../Sources/CEngine/levelmatch.h"
#include "../Sources/CEngine/eq.h"
#include "../Sources/CEngine/loudness.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static int fails = 0;
#define CHECK(cond, ...) do { int ok_ = (cond); printf(__VA_ARGS__); printf(" %s\n", ok_ ? "OK" : "FEHLER"); if (!ok_) fails++; } while (0)

/* Impulsantwort eines Equalizers (mono) */
static float *eq_ir(const VCEqBand *b, int nb, int n, double sr)
{
    float *h = calloc(n, sizeof(float)); h[0] = 1.0f;
    EqBank *e = eq_create(1); eq_set(e, 0, b, nb);
    eq_process(e, 0, h, h, n, sr);
    eq_free(e);
    return h;
}

/* rosa Rauschen (P. Kellet), Lautheit vorher/nachher mit demselben Equalizer und Angleich */
static double lufs_change(const VCEqBand *b, int nb, double gainDb, double sr)
{
    const int n = (int)(sr * 20);
    float *x = malloc(sizeof(float) * n), *y = malloc(sizeof(float) * n);
    unsigned seed = 1; double b0 = 0, b1 = 0, b2 = 0, b3 = 0, b4 = 0, b5 = 0, b6 = 0;
    for (int i = 0; i < n; i++) {
        seed = seed * 1664525u + 1013904223u; double w = ((seed >> 8) / 8388608.0 - 1.0);
        b0 = 0.99886 * b0 + w * 0.0555179; b1 = 0.99332 * b1 + w * 0.0750759; b2 = 0.96900 * b2 + w * 0.1538520;
        b3 = 0.86650 * b3 + w * 0.3104856; b4 = 0.55000 * b4 + w * 0.5329522; b5 = -0.7616 * b5 - w * 0.0168980;
        x[i] = (float)(0.05 * (b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362)); b6 = w * 0.115926;
    }
    EqBank *e = eq_create(1); eq_set(e, 0, b, nb);
    eq_process(e, 0, x, y, n, sr); eq_free(e);
    const float g = powf(10.0f, (float)gainDb / 20.0f);
    for (int i = 0; i < n; i++) y[i] *= g;
    Loudness *a = lufs_create(sr), *c = lufs_create(sr);
    lufs_process(a, x, x, n); lufs_process(c, y, y, n);
    double d = lufs_integrated(c) - lufs_integrated(a);
    lufs_destroy(a); lufs_destroy(c); free(x); free(y);
    return d;
}

int main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    puts("Lautheitsangleich (Faltung):");
    {   float h[4096] = { 0.5f };
        double g = lm_power_gain(h, 4096, 48000, NULL, 0);
        CHECK(fabs(-10 * log10(g) - 6.0206) < 0.001, "  Filter 0,5 · Dirac: Angleich %+.3f dB (erwartet +6,021)", -10 * log10(g)); }
    {   float h[4096] = { 0 }; h[100] = 1.0f;          /* reine Verzögerung */
        double g = lm_power_gain(h, 4096, 44100, NULL, 0);
        CHECK(fabs(10 * log10(g)) < 0.001, "  Reine Verzögerung: %+.4f dB", 10 * log10(g)); }

    /* typische Raumkorrektur: Bass -10 dB unter 150 Hz, Mode bei 60 Hz -8 dB, Höhen -3 dB */
    const double rates[2] = { 44100, 96000 };
    for (int r = 0; r < 2; r++) {
        const double sr = rates[r];
        VCEqBand b[3] = { { VC_EQ_LOWSHELF, 150, -10, 0.707f, 1 }, { VC_EQ_PEAK, 60, -8, 5, 1 }, { VC_EQ_HIGHSHELF, 6000, -3, 0.707f, 1 } };
        const int n = (int)sr;                            /* 1 s Impulsantwort */
        float *h = eq_ir(b, 3, n, sr);
        double db = -10 * log10(lm_power_gain(h, n, sr, NULL, 0));
        double before = lufs_change(b, 3, 0, sr), after = lufs_change(b, 3, db, sr);
        CHECK(fabs(after) < 0.5 && before < -1, "  %.1f kHz, Bass -10 dB / Mode -8 dB / Höhen -3 dB: ohne Angleich %+.2f LU, Angleich %+.2f dB → danach %+.2f LU",
              sr / 1000, before, db, after);
        free(h);
    }
    /* Lautsprecher im System: Tieftöner mit Tiefpass 2 kHz, Filter hebt nur über 5 kHz an → kaum Angleich */
    {   const double sr = 48000; const int n = 48000;
        VCEqBand b[1] = { { VC_EQ_HIGHSHELF, 6000, 6, 0.707f, 1 } };
        float *h = eq_ir(b, 1, n, sr);
        VCSpeaker woofer = { 0, 0, VC_XO_OFF, 0, VC_XO_LR24, 2000, 0, 0, 0, 0 };
        double full = -10 * log10(lm_power_gain(h, n, sr, NULL, 0)), band = -10 * log10(lm_power_gain(h, n, sr, &woofer, 1));
        CHECK(fabs(band) < 0.3 && full < -1.0, "  Tieftöner (LR24 bis 2 kHz), Filter +6 dB über 6 kHz: Angleich im Durchlassbereich %+.2f dB (ganzer Bereich wäre %+.2f dB)", band, full);
        /* Zwei-Wege: Tief- und Hochtöner am selben Filter → Vereinigung ≈ ganzer Bereich, Balance bleibt */
        VCSpeaker twoWay[2] = { woofer, { 1, 0, VC_XO_LR24, 2000, VC_XO_OFF, 0, 0, 0, 0, 0 } };
        double both = -10 * log10(lm_power_gain(h, n, sr, twoWay, 2));
        CHECK(fabs(both - full) < 0.1, "  Zwei-Wege-Box (LR24 2 kHz) mit einem Filter: %+.2f dB (wie ganzer Bereich %+.2f dB)", both, full);
        free(h); }
    if (fails) { printf("%d Fehler\n", fails); return 1; }
    puts("Lautheitsangleich-Test bestanden.");
    return 0;
}
