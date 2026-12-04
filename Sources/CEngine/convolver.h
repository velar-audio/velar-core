// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * convolver.h – Echtzeitfähige, gleichmäßig partitionierte FFT-Faltung
 * (Uniformly Partitioned Overlap-Save, UPOLS).
 *
 * - keine Speicherallokation im Audio-Thread
 * - konstante Latenz = blockSize Samples
 * - beliebige Aufrufgrößen in conv_process()
 */
#ifndef CONVOLVER_H
#define CONVOLVER_H

typedef struct Convolver Convolver;

/* ir: Impulsantwort (mono), irLen Samples. blockSize muss Zweierpotenz sein (64..8192). */
Convolver *conv_create(const float *ir, int irLen, int blockSize);
void       conv_destroy(Convolver *c);

/* Faltet n Samples. in und out dürfen identisch sein. Echtzeitsicher. */
void       conv_process(Convolver *c, const float *in, float *out, int n);

/* Nur mitlesen (z. B. während BYPASS): hält den Eingangsverlauf aktuell, rechnet aber keine Ausgabe.
 * Kostet etwa 1/P der vollen Faltung. Nach dem Wechsel zurück zu conv_process ist die Ausgabe ab der
 * nächsten Blockgrenze (spätestens nach blockSize Samples) wieder exakt. */
void       conv_process_idle(Convolver *c, const float *in, int n);

/* Setzt den internen Zustand zurück (Stille). */
void       conv_reset(Convolver *c);

int        conv_latency(const Convolver *c);

#endif
