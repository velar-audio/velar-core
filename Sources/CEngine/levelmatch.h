// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * levelmatch.h – Lautheitsangleich für Faltungsfilter.
 *
 * Wie stark verändert ein Korrekturfilter die Lautheit? Gemessen wie LUFS (K-Bewertung) für Musik mit
 * rosa Spektrum (gleiche Energie je Oktave), 20 Hz … 20 kHz. Ergebnis: mittlere Leistungsverstärkung
 * (1 = gleich laut). Optional nur im Durchlassbereich einer Frequenzweiche (Lautsprecher im System).
 */
#ifndef LEVELMATCH_H
#define LEVELMATCH_H

#include "vcengine.h"

/* Mittlere gewichtete Leistungsverstärkung des Filters h (n Samples bei sr). ≤ 0 bei Fehler.
 * xo: Weichen der Lautsprecher, die das Filter wiedergeben; es zählt die Vereinigung ihrer Durchlassbereiche
 * (Summe der Beträge, höchstens 1). nxo = 0: ganzer Bereich. */
double lm_power_gain(const float *h, int n, double sr, const VCSpeaker *xo, int nxo);

#endif
