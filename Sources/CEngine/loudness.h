// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * loudness.h – Lautheitsmessung nach ITU-R BS.1770-4 / EBU R128 (Stereo, L und R mit Gewicht 1,0)
 *
 *  - K-Bewertung (Hochregal + RLB-Hochpass), Koeffizienten für jede Sample-Rate berechnet
 *  - 400-ms-Blöcke mit 75 % Überlappung (Schritt 100 ms)
 *  - Integrated: absolutes Gate -70 LUFS, relatives Gate -10 LU
 *  - Momentary (400 ms), Short-term (3 s)
 * Alle Funktionen außer create/destroy sind echtzeitsicher (keine Allokation).
 */
#ifndef LOUDNESS_H
#define LOUDNESS_H

typedef struct Loudness Loudness;

Loudness *lufs_create(double sampleRate);
void      lufs_destroy(Loudness *m);
void      lufs_set_rate(Loudness *m, double sampleRate);   /* behält die Integrated-Historie */
void      lufs_reset(Loudness *m);
void      lufs_process(Loudness *m, const float *L, const float *R, int n);

/* Werte in LUFS; -HUGE_VAL, solange kein Block das Gate passiert hat */
double    lufs_integrated(const Loudness *m);
double    lufs_momentary(const Loudness *m);
double    lufs_shortterm(const Loudness *m);
double    lufs_measured_seconds(const Loudness *m);       /* Dauer seit Reset */

#endif
