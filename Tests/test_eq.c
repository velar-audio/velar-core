// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* Prüft den parametrischen Equalizer (eq.c): Auslegung, Stabilität, Gleiten, Ein/Aus. */
#include "../Sources/CEngine/eq.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static int fails = 0;
#define CHECK(cond, ...) do { int ok_ = (cond); printf(__VA_ARGS__); printf(" %s\n", ok_ ? "OK" : "FEHLER"); if (!ok_) fails++; } while (0)

static double bdb(int type, double hz, double db, double q, double sr, double f)
{
    double re, im; eq_band_response(type, hz, db, q, sr, f, &re, &im);
    return 10 * log10(re * re + im * im + 1e-300);
}

/* Effektivwert-Pegel eines Sinus nach eq_process (eingeschwungen), über ganze Perioden gemessen */
static double run_db(EqBank *e, double f, double sr, int settle, int meas)
{
    static float buf[4096];
    double ph = 0, w = 2 * M_PI * f / sr, s2 = 0; long n = 0;
    const long period = lround(sr / f), use = (long)meas * 4096 / period * period;
    for (int k = 0; k < settle + meas; k++) {
        for (int i = 0; i < 4096; i++) { buf[i] = (float)(0.25 * sin(ph)); ph += w; if (ph > 2 * M_PI) ph -= 2 * M_PI; }
        eq_process(e, 0, buf, buf, 4096, sr);
        if (k >= settle) for (int i = 0; i < 4096 && n < use; i++) { s2 += (double)buf[i] * buf[i]; n++; }
    }
    return 10 * log10(s2 / n / (0.25 * 0.25 / 2));
}

int main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    puts("Equalizer – Auslegung (an das analoge Vorbild angepasst):");
    CHECK(fabs(bdb(VC_EQ_PEAK, 1000, 6, 1.4, 48000, 1000) - 6) < 1e-9, "  Glocke +6 dB: Mitte %+.4f dB", bdb(VC_EQ_PEAK, 1000, 6, 1.4, 48000, 1000));
    CHECK(fabs(bdb(VC_EQ_PEAK, 1000, -9, 4, 48000, 1000) + 9) < 1e-9, "  Glocke -9 dB Q 4: Mitte %+.4f dB", bdb(VC_EQ_PEAK, 1000, -9, 4, 48000, 1000));
    CHECK(fabs(bdb(VC_EQ_PEAK, 1000, 6, 1.4, 48000, 20)) < 0.01, "  Glocke weit weg (20 Hz): %+.4f dB", bdb(VC_EQ_PEAK, 1000, 6, 1.4, 48000, 20));
    CHECK(fabs(bdb(VC_EQ_LOWSHELF, 100, 6, 0.707, 48000, 5) - 6) < 0.05 && fabs(bdb(VC_EQ_LOWSHELF, 100, 6, 0.707, 48000, 10000)) < 0.01
          && fabs(bdb(VC_EQ_LOWSHELF, 100, 6, 0.707, 48000, 100) - 3) < 0.01,
          "  Tiefen-Kuhschwanz +6 dB: 5 Hz %+.2f · 100 Hz %+.2f (halber Hub) · 10 kHz %+.2f",
          bdb(VC_EQ_LOWSHELF, 100, 6, 0.707, 48000, 5), bdb(VC_EQ_LOWSHELF, 100, 6, 0.707, 48000, 100), bdb(VC_EQ_LOWSHELF, 100, 6, 0.707, 48000, 10000));
    CHECK(fabs(bdb(VC_EQ_HIGHSHELF, 8000, -4, 0.707, 48000, 22000) + 4) < 0.1 && fabs(bdb(VC_EQ_HIGHSHELF, 8000, -4, 0.707, 48000, 100)) < 0.01
          && fabs(bdb(VC_EQ_HIGHSHELF, 8000, -4, 0.707, 48000, 8000) + 2) < 0.01,
          "  Höhen-Kuhschwanz -4 dB: 100 Hz %+.2f · 8 kHz %+.2f · 22 kHz %+.2f",
          bdb(VC_EQ_HIGHSHELF, 8000, -4, 0.707, 48000, 100), bdb(VC_EQ_HIGHSHELF, 8000, -4, 0.707, 48000, 8000), bdb(VC_EQ_HIGHSHELF, 8000, -4, 0.707, 48000, 22000));
    CHECK(fabs(bdb(VC_EQ_HIGHPASS, 80, 0, 0.7071, 48000, 80) + 3.01) < 0.01 && fabs(bdb(VC_EQ_HIGHPASS, 80, 0, 0.7071, 48000, 20) + 24.1) < 0.1,
          "  Hochpass 80 Hz Q 0,707: 80 Hz %+.2f dB · 20 Hz %+.2f dB (12 dB/Okt)",
          bdb(VC_EQ_HIGHPASS, 80, 0, 0.7071, 48000, 80), bdb(VC_EQ_HIGHPASS, 80, 0, 0.7071, 48000, 20));
    CHECK(fabs(bdb(VC_EQ_LOWPASS, 5000, 0, 0.7071, 48000, 5000) + 3.01) < 0.01, "  Tiefpass 5 kHz: 5 kHz %+.2f dB", bdb(VC_EQ_LOWPASS, 5000, 0, 0.7071, 48000, 5000));
    CHECK(bdb(VC_EQ_NOTCH, 50, 0, 5, 48000, 50) < -100 && fabs(bdb(VC_EQ_NOTCH, 50, 0, 5, 48000, 500)) < 0.01,
          "  Kerbe 50 Hz: 50 Hz %.0f dB · 500 Hz %+.3f dB", bdb(VC_EQ_NOTCH, 50, 0, 5, 48000, 50), bdb(VC_EQ_NOTCH, 50, 0, 5, 48000, 500));

    /* Kein „Zusammenstauchen“ nahe Nyquist: Abweichung vom analogen Vorbild bis 20 kHz (bilinear zum Vergleich) */
    {
        struct { int t; double hz, db, q, tolM, minGain; const char *n; } T[] = {
            { VC_EQ_PEAK, 10000, 6, 1.0, 0.45, 1.5, "Glocke 10 kHz +6 dB Q 1" },
            { VC_EQ_PEAK, 16000, -6, 2.0, 1.4, 2.0, "Glocke 16 kHz -6 dB Q 2" },
            { VC_EQ_HIGHSHELF, 8000, 4, 0.707, 0.05, 0.2, "Höhen-Kuhschwanz 8 kHz +4 dB" },
            { VC_EQ_HIGHSHELF, 12000, -6, 0.707, 0.2, 0.8, "Höhen-Kuhschwanz 12 kHz -6 dB" },
            { VC_EQ_LOWPASS, 12000, 0, 0.707, 1.0, 10, "Tiefpass 12 kHz" },
            { VC_EQ_NOTCH, 15000, 0, 4, 0.25, 5, "Kerbe 15 kHz Q 4" } };
        for (unsigned k = 0; k < sizeof T / sizeof T[0]; k++) {
            double em = 0, eb = 0, cb[5];
            eq_design_rbj(T[k].t, T[k].hz, T[k].db, T[k].q, 44100, cb);
            for (int i = 0; i <= 400; i++) {
                double f = 20 * pow(1000, i / 400.0), a = eq_analog_db(T[k].t, T[k].hz, T[k].db, T[k].q, f);
                if (a < -20) continue;                         /* tiefe Kerben/Sperrbereich: dB-Vergleich sinnlos */
                double m = bdb(T[k].t, T[k].hz, T[k].db, T[k].q, 44100, f);
                double w = 2 * M_PI * f / 44100, c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);
                double nr = cb[0] + cb[1] * c1 + cb[2] * c2, ni = -(cb[1] * s1 + cb[2] * s2);
                double dr = 1 + cb[3] * c1 + cb[4] * c2, di = -(cb[3] * s1 + cb[4] * s2);
                double b = 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di));
                if (fabs(m - a) > em) em = fabs(m - a);
                if (fabs(b - a) > eb) eb = fabs(b - a);
            }
            CHECK(em < T[k].tolM && eb > T[k].minGain, "  44,1 kHz, %-32s Abweichung vom Analogen bis 20 kHz: %.2f dB (bilinear %.2f dB)", T[k].n, em, eb);
        }
        /* tiefer und mittlerer Bereich: praktisch identisch mit dem Analogen */
        double worst = 0;
        for (int t = VC_EQ_PEAK; t <= VC_EQ_LOWPASS; t++)
            for (double hz = 20; hz <= 2000; hz *= 1.5)
                for (int i = 0; i <= 100; i++) {
                    double f = 20 * pow(1000, i / 100.0), a = eq_analog_db(t, hz, 6, 1.0, f);
                    if (a < -20 || f > 5000) continue;
                    double e = fabs(bdb(t, hz, 6, 1.0, 48000, f) - a); if (e > worst) worst = e;
                }
        CHECK(worst < 0.02, "  Bänder 20 Hz … 2 kHz (alle Typen), bis 5 kHz: max. Abweichung vom Analogen %.4f dB", worst);
    }

    /* Stabilität: alle Pole im Einheitskreis, auch an den Grenzen */
    {
        int stable = 1, n = 0;
        double rates[] = { 44100, 48000, 96000, 192000 }, hzs[] = { 1, 5, 20, 1000, 20000, 30000, 1e6 }, qs[] = { 0.01, 0.05, 0.707, 10, 50, 500 }, dbs[] = { -60, -40, -12, 0, 12, 40, 60 };
        for (int r = 0; r < 4; r++) for (int t = 0; t <= VC_EQ_NOTCH; t++) for (int h = 0; h < 7; h++) for (int q = 0; q < 6; q++) for (int d = 0; d < 7; d++) {
            EqBank *e = eq_create(1);
            VCEqBand b = { t, (float)hzs[h], (float)dbs[d], (float)qs[q], 1 };
            eq_set(e, 0, &b, 1);
            float x[64] = { 1.0f };
            eq_process(e, 0, x, x, 64, rates[r]);
            const EqBandState *s = &e->st[0][0];
            /* Stabilitätsdreieck: |a2| < 1 und |a1| < 1 + a2 */
            if (!(fabs(s->a2) < 1.0 && fabs(s->a1) < 1.0 + s->a2)) stable = 0;
            for (int i = 0; i < 64; i++) if (!isfinite(x[i])) stable = 0;
            eq_free(e); n++;
        }
        CHECK(stable, "  %d Auslegungen (Grenzen 1 Hz … 1 MHz, Q 0,01 … 500, ±60 dB, 44,1 … 192 kHz): alle stabil", n);
    }

    puts("Equalizer – Verarbeitung:");
    {   /* tiefe, schmale Glocke bei 192 kHz: double-Rechnung trifft den Sollwert.
           Anhebung: Polgüte = Q·√A → Abklingzeit 2·10/(π·20 Hz) ≈ 0,32 s, daher 3,4 s einschwingen */
        EqBank *e = eq_create(1);
        VCEqBand b = { VC_EQ_PEAK, 20, 12, 10, 1 };
        eq_set(e, 0, &b, 1);
        double got = run_db(e, 20, 192000, 160, 40);
        CHECK(fabs(got - 12) < 0.005, "  Glocke 20 Hz Q 10 +12 dB bei 192 kHz: %+.3f dB", got);
        eq_free(e);
    }
    {   /* Frequenz gleitet live 100 Hz → 1 kHz und erreicht das Ziel genau */
        EqBank *e = eq_create(1);
        VCEqBand b = { VC_EQ_PEAK, 100, -8, 2, 1 };
        eq_set(e, 0, &b, 1);
        double a = run_db(e, 1000, 48000, 4, 4);
        b.freqHz = 1000; eq_set(e, 0, &b, 1);
        double c = run_db(e, 1000, 48000, 10, 10);
        CHECK(fabs(a) < 0.2 && fabs(c + 8) < 0.02 && e->st[0][0].hz == 1000.0, "  Gleiten 100 Hz → 1 kHz: bei 1 kHz vorher %+.2f, danach %+.3f dB (Ziel exakt)", a, c);
        /* Aus → durchlässig, danach Ein mit neuen Werten ohne Gleiten aus alten */
        b.enabled = 0; eq_set(e, 0, &b, 1);
        double off = run_db(e, 1000, 48000, 4, 10);
        b.enabled = 1; b.freqHz = 3000; b.gainDb = 6; eq_set(e, 0, &b, 1);
        double on = run_db(e, 3000, 48000, 4, 10);
        CHECK(fabs(off) < 0.001 && fabs(on - 6) < 0.02, "  Band aus: %+.4f dB · wieder ein (3 kHz +6): %+.3f dB", off, on);
        eq_free(e);
    }
    {   /* ungültige Werte (NaN, 0) ergeben ein gültiges Filter */
        EqBank *e = eq_create(2);
        VCEqBand b[2] = { { 99, NAN, NAN, 0, 1 }, { VC_EQ_HIGHPASS, -5, 0, -1, 1 } };
        eq_set(e, 1, b, 2);
        eq_set_preamp(e, 1, NAN);
        static float x[4096]; for (int i = 0; i < 4096; i++) x[i] = (float)sin(i * 0.1);
        eq_process(e, 1, x, x, 4096, 48000);
        int fin = 1; for (int i = 0; i < 4096; i++) if (!isfinite(x[i])) fin = 0;
        CHECK(fin, "  Unsinnige Eingaben (NaN, Typ 99, Q ≤ 0, negative Frequenz): Ausgabe endlich");
        eq_free(e);
    }
    {   /* mehr als VC_EQ_MAX_BANDS: Rest wird ignoriert, kein Überlauf */
        EqBank *e = eq_create(1);
        VCEqBand many[40]; for (int i = 0; i < 40; i++) many[i] = (VCEqBand){ VC_EQ_PEAK, 1000, 1, 1, 1 };
        eq_set(e, 0, many, 40);
        double got = run_db(e, 1000, 48000, 20, 10);
        CHECK(fabs(got - VC_EQ_MAX_BANDS) < 0.05, "  40 Bänder à +1 dB übergeben: %+.2f dB (= %d Bänder)", got, VC_EQ_MAX_BANDS);
        eq_free(e);
    }

    if (fails) { printf("%d Fehler\n", fails); return 1; }
    puts("EQ-Test bestanden.");
    return 0;
}
