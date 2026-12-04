// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* Tests für spectrum.c: Real-FFT, Kalibrierung, Kanäle, Tilt, Glättung, Mittelung, Peak-Hold */
#include "../Sources/CEngine/spectrum.c"
#include <stdio.h>
#include <assert.h>

#define SR 48000.0
#define PTS 600
static float cur[PTS], pk[PTS];
static unsigned long rng = 12345;
static double urand(void) { rng = rng * 6364136223846793005UL + 1442695040888963407UL; return ((rng >> 11) & ((1UL << 53) - 1)) / (double)(1UL << 53); }
static double gauss(void) { double u = urand() + 1e-12, v = urand(); return sqrt(-2 * log(u)) * cos(2 * M_PI * v); }

static long t0 = 0;
/* speist sec Sekunden ein, in Häppchen wie die Oberfläche (60 Hz), und ruft jedes Mal curve() */
static void feed(VCSpectrum *s, double sec, double aL, double aR, double f, double phR, int noise)
{
    static float buf[2 * 800];
    long n = (long)(sec * SR);
    while (n > 0) {
        int m = n > 800 ? 800 : (int)n;
        for (int i = 0; i < m; i++) {
            double t = (double)(t0 + i) / SR;
            if (noise) { buf[2*i] = (float)(aL * gauss()); buf[2*i+1] = (float)(aR * gauss()); }
            else { buf[2*i] = (float)(aL * sin(2 * M_PI * f * t)); buf[2*i+1] = (float)(aR * sin(2 * M_PI * f * t + phR)); }
        }
        t0 += m; n -= m;
        vc_spectrum_push(s, buf, m);
        vc_spectrum_curve(s, 20, 20000, PTS, cur, pk);
    }
}
static int idx_of(double f) { return (int)lround(log(f / 20.0) / log(1000.0) * (PTS - 1)); }
static double maxdb(const float *c) { double m = -999; for (int i = 0; i < PTS; i++) if (c[i] > m) m = c[i]; return m; }
static int argmax(const float *c) { int a = 0; for (int i = 1; i < PTS; i++) if (c[i] > c[a]) a = i; return a; }
static double fat(int i) { return 20.0 * pow(1000.0, (double)i / (PTS - 1)); }
static void cfg(VCSpectrum *s, int n, int ch, int sp, int sm, float tilt)
{
    VCSpectrumConfig c = { n, ch, sp, sm, tilt, SR };
    vc_spectrum_configure(s, &c);
    vc_spectrum_reset(s, 0);
    memset(s->hist, 0, sizeof(float) * (size_t)s->N); s->filled = 0; s->newSamples = 0;   /* jeder Test frisch */
}
#define CHECK(desc, cond, fmt, ...) do { int ok_ = (cond); printf("  %-46s " fmt " %s\n", desc, __VA_ARGS__, ok_ ? "OK" : "FEHLER"); assert(ok_); } while (0)

int main(void)
{
    puts("Spektrumanalysator:");
    VCSpectrum *s = vc_spectrum_create();
    assert(s);

    /* 1) Real-FFT gegen naive DFT (N = 1024, Zufallssignal) */
    {
        cfg(s, 1024, 0, 0, 0, 0);
        static double x[1024], P[513];
        for (int j = 0; j < 1024; j++) x[j] = urand() - 0.5;
        for (int j = 0; j < 512; j++) { s->z[2*j] = (float)x[2*j]; s->z[2*j+1] = (float)x[2*j+1]; }
        real_power(s, P);
        double maxRel = 0;
        for (int k = 0; k <= 512; k++) {
            double re = 0, im = 0;
            for (int j = 0; j < 1024; j++) { re += x[j] * cos(2 * M_PI * k * j / 1024); im -= x[j] * sin(2 * M_PI * k * j / 1024); }
            double ref = (re * re + im * im) * s->scale * s->scale;
            double rel = fabs(P[k] - ref) / (ref + 1e-9);
            if (rel > maxRel) maxRel = rel;
        }
        CHECK("Real-FFT = DFT (alle 513 Bins)", maxRel < 1e-3, "max. rel. Fehler %.1e", maxRel);
    }

    /* 2) Kalibrierung: Sinus 0,5 genau auf einem Bin → -6,02 dBFS */
    cfg(s, 8192, 0, 0, 0, 0);
    double df = SR / 8192;
    feed(s, 0.5, 0.5, 0.5, 170 * df, 0, 0);
    { int a = argmax(cur);
      CHECK("Sinus 0,5 @ 996 Hz (auf Bin), L+R", fabs(maxdb(cur) + 6.02) < 0.05, "%+.2f dBFS bei %.0f Hz", maxdb(cur), fat(a));
      CHECK("Frequenz der Spitze", fabs(log2(fat(a) / (170 * df))) < 0.02, "%.1f Hz", fat(a)); }
    cfg(s, 8192, 0, 0, 0, 0);
    feed(s, 0.5, 0.5, 0.5, 1000, 0, 0);
    CHECK("Sinus 0,5 @ 1 kHz (zwischen Bins)", maxdb(cur) < -6.0 && maxdb(cur) > -7.5, "%+.2f dBFS (Hann: max. -1,42 dB)", maxdb(cur));
    cfg(s, 32768, 0, 0, 0, 0);
    feed(s, 1.5, 1.0, 1.0, 100 * SR / 32768, 0, 0);
    CHECK("Sinus 1,0 @ 146 Hz, FFT 32768", fabs(maxdb(cur)) < 0.05, "%+.2f dBFS", maxdb(cur));
    cfg(s, 4096, 0, 0, 0, 0);
    feed(s, 0.3, 0.1, 0.1, 400 * SR / 4096, 0, 0);
    CHECK("Sinus 0,1 @ 4,7 kHz, FFT 4096", fabs(maxdb(cur) + 20.0) < 0.05, "%+.2f dBFS", maxdb(cur));

    /* 3) Kanalwahl: Sinus nur links */
    {
        const char *nm[4] = { "L+R", "L", "R", "Seite" };
        double expect[4] = { -12.04, -6.02, -999, -12.04 };
        for (int ch = 0; ch < 4; ch++) {
            cfg(s, 8192, ch, 0, 0, 0);
            feed(s, 0.5, 0.5, 0.0, 170 * df, 0, 0);
            char d[64]; snprintf(d, sizeof d, "nur links, Kanal %s", nm[ch]);
            int ok = expect[ch] < -900 ? maxdb(cur) < -150 : fabs(maxdb(cur) - expect[ch]) < 0.05;
            CHECK(d, ok, "%+.2f dBFS", maxdb(cur));
        }
        cfg(s, 8192, 3, 0, 0, 0);
        feed(s, 0.5, 0.5, 0.5, 170 * df, 0, 0);
        CHECK("Mono-Signal, Kanal Seite", maxdb(cur) < -150, "%+.1f dBFS", maxdb(cur));
    }

    /* 4) Tilt um 1 kHz */
    cfg(s, 8192, 0, 0, 0, 4.5f);
    feed(s, 0.5, 0.5, 0.5, 341 * df, 0, 0);
    { double exp_ = -6.02 + 4.5 * log2(341 * df / 1000);
      CHECK("Tilt 4,5 dB/Okt, Sinus @ 2 kHz", fabs(maxdb(cur) - exp_) < 0.05, "%+.2f dBFS (erwartet %+.2f)", maxdb(cur), exp_); }

    /* 5) Weißes Rauschen: Glättung beruhigt, Tilt neigt um genau x dB/Oktave */
    {
        double sd[2], slope[3];
        int sms[2] = { 0, 3 };
        for (int k = 0; k < 2; k++) {
            cfg(s, 8192, 1, 0, sms[k], 0);
            feed(s, 1.0, 0.1, 0.1, 0, 0, 1);
            int a = idx_of(1000), b = idx_of(8000); double m = 0, q = 0;
            for (int i = a; i <= b; i++) { m += cur[i]; q += cur[i] * cur[i]; }
            m /= (b - a + 1); sd[k] = sqrt(q / (b - a + 1) - m * m);
        }
        CHECK("Rauschen: 1/3 Okt. glatter als ohne Glättung", sd[1] < sd[0] / 3, "Streuung %.2f → %.2f dB", sd[0], sd[1]);
        float tilts[3] = { 0, 3, 4.5f };
        for (int k = 0; k < 3; k++) {
            cfg(s, 8192, 1, 3, 3, tilts[k]);                        /* Langzeitmittel, 1/3 Oktave */
            feed(s, 4.0, 0.1, 0.1, 0, 0, 1);
            int a = idx_of(200), b = idx_of(10000); double sx = 0, sy = 0, sxx = 0, sxy = 0; int n = 0;
            for (int i = a; i <= b; i++) { double x = log2(fat(i)); sx += x; sy += cur[i]; sxx += x * x; sxy += x * cur[i]; n++; }
            slope[k] = (n * sxy - sx * sy) / (n * sxx - sx * sx);
            char d[64]; snprintf(d, sizeof d, "Rauschen, Tilt %.1f dB/Okt: Steigung", tilts[k]);
            CHECK(d, fabs(slope[k] - tilts[k]) < 0.25, "%+.2f dB/Okt", slope[k]);
        }
    }

    /* 6) Mittelung: Ton 1 s, dann Stille */
    {
        cfg(s, 8192, 0, 0, 0, 0);                                  /* schnell */
        feed(s, 1.0, 0.5, 0.5, 170 * df, 0, 0);
        feed(s, 1.2, 0, 0, 0, 0, 0);
        CHECK("FAST: 1,2 s nach Tonende abgefallen (τ 0,12 s)", maxdb(cur) < -40, "%+.1f dBFS", maxdb(cur));
        CHECK("Peak-Hold hält die Spitze", fabs(maxdb(pk) + 6.02) < 0.05, "%+.2f dBFS", maxdb(pk));
        vc_spectrum_reset(s, 1); vc_spectrum_curve(s, 20, 20000, PTS, cur, pk);
        CHECK("Peak-Hold zurückgesetzt", maxdb(pk) < -40, "%+.1f dBFS", maxdb(pk));

        cfg(s, 8192, 0, 2, 0, 0);                                  /* langsam, τ = 2 s */
        feed(s, 6.0, 0.5, 0.5, 170 * df, 0, 0);
        feed(s, 0.5, 0, 0, 0, 0, 0);
        double exp_ = -6.02 + 10 * log10(exp(-(0.5 - 0.5 * 8192 / SR) / 2.0));
        CHECK("SLOW: 0,5 s nach Tonende", fabs(maxdb(cur) - exp_) < 0.6, "%+.2f dBFS (≈ %+.2f)", maxdb(cur), exp_);

        cfg(s, 8192, 0, 3, 0, 0);                                  /* Langzeitmittel */
        feed(s, 2.0, 0.5, 0.5, 170 * df, 0, 0);
        feed(s, 2.0, 0, 0, 0, 0, 0);
        CHECK("LONG: halbe Zeit Ton, halbe Zeit Stille", fabs(maxdb(cur) + 9.03) < 0.3, "%+.2f dBFS (≈ -9,03 = -6,02 - 3,01)", maxdb(cur));
    }

    /* 7) Capture: Umriss energiegleich über die Aufnahmezeit, Stopp hält, Clear löscht */
    {
        static float cap[PTS], cap2[PTS]; double sec = 0;
        cfg(s, 8192, 0, 0, 0, 0);
        CHECK("Capture: anfangs kein Umriss", vc_spectrum_capture_curve(s, PTS, cap, &sec) == 0, "%d", 0);
        vc_spectrum_capture_start(s);
        feed(s, 2.0, 0.5, 0.5, 170 * df, 0, 0);
        feed(s, 2.0, 0, 0, 0, 0, 0);
        int has = vc_spectrum_capture_curve(s, PTS, cap, &sec);
        CHECK("Capture: 2 s Ton + 2 s Stille", has && fabs(maxdb(cap) + 9.03) < 0.4, "%+.2f dBFS (≈ -9,03)", maxdb(cap));
        CHECK("Capture: Aufnahmezeit", fabs(sec - 4.0) < 0.02, "%.3f s", sec);
        CHECK("Capture: Spitze an der richtigen Frequenz", fabs(log2(fat(argmax(cap)) / (170 * df))) < 0.02, "%.1f Hz", fat(argmax(cap)));
        for (int i = 0; i < 20; i++) vc_spectrum_curve(s, 20, 20000, PTS, cur, pk);   /* Oberfläche läuft, keine Daten */
        vc_spectrum_capture_curve(s, PTS, cap2, &sec);
        CHECK("Capture: ohne Daten (pausiert) zählt keine Zeit", fabs(sec - 4.0) < 0.02 && cap2[argmax(cap)] == cap[argmax(cap)], "%.3f s", sec);
        vc_spectrum_capture_stop(s);
        feed(s, 1.0, 0.9, 0.9, 0, 0, 1);                       /* lautes Rauschen nach dem Stopp */
        vc_spectrum_capture_curve(s, PTS, cap2, &sec);
        double diff = 0; for (int i = 0; i < PTS; i++) diff = fmax(diff, fabs(cap2[i] - cap[i]));
        CHECK("Capture: nach Stopp unverändert", diff < 1e-6 && !vc_spectrum_capturing(s), "Abweichung %.1e", diff);
        vc_spectrum_capture_start(s);                          /* neuer Start ersetzt den alten Umriss */
        feed(s, 3.0, 0.1, 0.1, 341 * df, 0, 0);               /* Einschwingen (Fenster + FAST) kostet ~0,3 dB */
        vc_spectrum_capture_curve(s, PTS, cap2, &sec);
        CHECK("Capture: Neustart ersetzt den Umriss", fabs(maxdb(cap2) + 20.0) < 0.45 && fabs(fat(argmax(cap2)) / (341 * df) - 1) < 0.02,
              "%+.2f dBFS bei %.0f Hz", maxdb(cap2), fat(argmax(cap2)));
        vc_spectrum_capture_clear(s);
        CHECK("Capture: Reset löscht", vc_spectrum_capture_curve(s, PTS, cap2, &sec) == 0 && !vc_spectrum_capturing(s), "%.1f s", sec);
    }

    /* 8) Oberhalb Nyquist nichts anzeigen */
    { VCSpectrumConfig c = { 8192, 0, 0, 0, 0, 32000.0 }; vc_spectrum_configure(s, &c);
      feed(s, 0.5, 0.1, 0.1, 0, 0, 1);
      CHECK("32 kHz: über 16 kHz keine Werte", cur[idx_of(18000)] <= FLOOR_DB && cur[idx_of(10000)] > -150, "%.0f / %.0f dB", cur[idx_of(18000)], cur[idx_of(10000)]); }

    vc_spectrum_destroy(s);
    puts("Spektrumanalysator OK");
    return 0;
}
