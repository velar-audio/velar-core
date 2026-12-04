// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* Tests der Frequenzweichen-Filter */
#include "../Sources/CEngine/xover.h"
#include <stdio.h>
#include <math.h>
#include <assert.h>
#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
static double magdb(const XOFilter *f, double hz) { double r, i; xo_response(f, hz, &r, &i); return 10 * log10(r * r + i * i); }
#define CHECK(desc, cond, fmt, ...) do { int ok_ = (cond); printf("  %-48s " fmt " %s\n", desc, __VA_ARGS__, ok_ ? "OK" : "FEHLER"); assert(ok_); } while (0)

int main(void)
{
    puts("Frequenzweichen:");
    const char *nm[8] = { "", "BW 6", "BW 12", "LR 12", "BW 18", "BW 24", "LR 24", "LR 48" };
    const int order[8] = { 0, 1, 2, 2, 3, 4, 4, 8 };
    const double atFc[8] = { 0, -3.01, -3.01, -6.02, -3.01, -3.01, -6.02, -6.02 };
    XOFilter hp, lp; char d[96];
    for (int t = 1; t <= 7; t++) {
        xo_design(&hp, t, 1, 2000, 48000); xo_design(&lp, t, 0, 2000, 48000);
        double h = magdb(&hp, 2000), l = magdb(&lp, 2000);
        snprintf(d, sizeof d, "%s: Hoch- und Tiefpass am Trennpunkt 2 kHz", nm[t]);
        CHECK(d, fabs(h - atFc[t]) < 0.02 && fabs(l - atFc[t]) < 0.02, "%+.2f / %+.2f dB", h, l);
        double sHP = magdb(&hp, 2000.0 / 16) - magdb(&hp, 2000.0 / 32);
        xo_design(&lp, t, 0, 100, 192000);              /* weit unter Nyquist: keine Verzerrung durch die Transformation */
        double sLP = magdb(&lp, 100.0 * 16) - magdb(&lp, 100.0 * 32);
        snprintf(d, sizeof d, "%s: Steilheit (soll %d dB/Okt)", nm[t], 6 * order[t]);
        CHECK(d, fabs(sHP - 6 * order[t]) < 0.4 && fabs(sLP - 6 * order[t]) < 0.4, "HP %.1f · TP %.1f dB/Okt", sHP, sLP);
        double pass = magdb(&hp, 2000.0 * 8);
        snprintf(d, sizeof d, "%s: Durchlassbereich (3 Okt. über fc)", nm[t]);
        CHECK(d, fabs(pass) < 0.12, "%+.3f dB", pass);
    }
    /* Linkwitz-Riley: Summe beider Zweige flach (LR12 mit invertiertem Hochpass) */
    int lr[3] = { 3, 6, 7 }; double sign[3] = { -1, 1, 1 };
    for (int k = 0; k < 3; k++) {
        xo_design(&hp, lr[k], 1, 1500, 96000); xo_design(&lp, lr[k], 0, 1500, 96000);
        double worst = 0;
        for (double f = 20; f <= 20000; f *= 1.02) {
            double hr, hi, lr_, li; xo_response(&hp, f, &hr, &hi); xo_response(&lp, f, &lr_, &li);
            double sr = lr_ + sign[k] * hr, si = li + sign[k] * hi;
            double db = 10 * log10(sr * sr + si * si);
            if (fabs(db) > worst) worst = fabs(db);
        }
        snprintf(d, sizeof d, "%s: Summe HP + TP 20 Hz – 20 kHz%s", nm[lr[k]], k == 0 ? " (HP invertiert)" : "");
        CHECK(d, worst < 0.01, "max. %.4f dB", worst);
    }
    /* Zeitbereich = berechneter Frequenzgang (LR24 Hochpass 80 Hz, Sinus 60 Hz) */
    {
        xo_design(&hp, 6, 1, 80, 48000);
        XOState st[XO_MAX_SECT] = { { 0, 0 } };
        double pk = 0;
        for (long n = 0; n < 48000 * 2; n++) {
            double y = xo_run(&hp, st, sin(2 * M_PI * 60 * n / 48000.0));
            if (n > 48000 && fabs(y) > pk) pk = fabs(y);
        }
        double expect = magdb(&hp, 60);
        CHECK("LR24 HP 80 Hz, Sinus 60 Hz: Zeitbereich = Rechnung", fabs(20 * log10(pk) - expect) < 0.02, "%+.2f dB (%+.2f)", 20 * log10(pk), expect);
    }
    /* sehr tiefe Trennfrequenz bei hoher Rate bleibt stabil */
    {
        xo_design(&hp, 7, 1, 20, 192000);
        XOState st[XO_MAX_SECT] = { { 0, 0 } };
        double mx = 0;
        for (long n = 0; n < 192000; n++) { double y = xo_run(&hp, st, n == 0 ? 1.0 : 0.0); if (fabs(y) > mx) mx = fabs(y); if (n > 190000) assert(fabs(y) < 1e-3); }
        CHECK("LR48 HP 20 Hz @ 192 kHz: stabil, klingt ab", mx < 2.0, "max. %.3f", mx);
    }
    puts("Frequenzweichen OK");
    return 0;
}
