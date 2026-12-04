// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* Prüft die Lautheitsmessung mit den Testfällen 1–5 aus EBU Tech 3341 (Toleranz ±0,1 LU). */
#include "../Sources/CEngine/loudness.h"
#include <stdio.h>
#include <stdlib.h>
#include <math.h>

typedef struct { double dbfs, seconds; } Seg;

static double run(double sr, const Seg *seg, int nseg, double *mom, double *st)
{
    Loudness *m = lufs_create(sr);
    const int B = 512; float L[512], R[512];
    double ph = 0, w = 2 * M_PI * 1000.0 / sr;
    for (int s = 0; s < nseg; s++) {
        double a = pow(10.0, seg[s].dbfs / 20.0);
        long total = lround(seg[s].seconds * sr);
        for (long done = 0; done < total; ) {
            int n = (int)(total - done < B ? total - done : B);
            for (int i = 0; i < n; i++) { L[i] = R[i] = (float)(a * sin(ph)); ph += w; }
            lufs_process(m, L, R, n);
            done += n;
        }
    }
    double I = lufs_integrated(m);
    if (mom) *mom = lufs_momentary(m);
    if (st) *st = lufs_shortterm(m);
    lufs_destroy(m);
    return I;
}

int main(void)
{
    int ok = 1;
    const Seg t1[] = {{-23, 20}};
    const Seg t2[] = {{-33, 20}};
    const Seg t3[] = {{-36, 10}, {-23, 60}, {-36, 10}};
    const Seg t4[] = {{-72, 10}, {-36, 10}, {-23, 60}, {-36, 10}, {-72, 10}};
    const Seg t5[] = {{-26, 20}, {-20, 20.1}, {-26, 20}};
    struct { const char *name; const Seg *s; int n; double expect; } cases[] = {
        {"Fall 1: Sinus -23 dBFS 20 s", t1, 1, -23.0},
        {"Fall 2: Sinus -33 dBFS 20 s", t2, 1, -33.0},
        {"Fall 3: -36/-23/-36 (rel. Gate)", t3, 3, -23.0},
        {"Fall 4: -72/-36/-23/-36/-72 (abs.+rel. Gate)", t4, 5, -23.0},
        {"Fall 5: -26/-20/-26", t5, 3, -23.0},
    };
    double rates[] = {48000, 44100, 96000};
    puts("Lautheit nach EBU Tech 3341 (Toleranz ±0,1 LU):");
    for (int r = 0; r < 3; r++)
        for (int c = 0; c < 5; c++) {
            double mom, st;
            double I = run(rates[r], cases[c].s, cases[c].n, &mom, &st);
            int good = fabs(I - cases[c].expect) <= 0.1;
            ok &= good;
            printf("  %6.0f Hz  %-44s I = %6.2f LUFS (soll %6.1f) %s\n", rates[r], cases[c].name, I, cases[c].expect, good ? "OK" : "FEHLER");
            if (c == 0) {
                int g2 = fabs(mom + 23) <= 0.1 && fabs(st + 23) <= 0.1; ok &= g2;
                printf("  %6.0f Hz  %-44s M = %6.2f, S = %6.2f %s\n", rates[r], "  Momentary/Short-term (Fall 1)", mom, st, g2 ? "OK" : "FEHLER");
            }
        }
    /* Stille: kein gültiger Wert */
    const Seg silence[] = {{-120, 5}};
    double I = run(48000, silence, 1, NULL, NULL);
    int g = isinf(I) && I < 0; ok &= g;
    printf("  Stille -> kein Integrated-Wert (%s) %s\n", isinf(I) ? "-inf" : "Zahl", g ? "OK" : "FEHLER");
    puts(ok ? "Lautheit OK" : "Lautheit FEHLER");
    return ok ? 0 : 1;
}
