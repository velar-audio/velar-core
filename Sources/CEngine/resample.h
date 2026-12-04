// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

#ifndef RESAMPLE_H
#define RESAMPLE_H
/* Offline-Resampling einer Impulsantwort (Kaiser-gefensterter Sinc).
 * Der Frequenzgang bleibt erhalten (Skalierung mit srIn/srOut).
 * Rückgabe: neu allokiertes Array (free()), Länge in *outN. */
float *vc_resample_ir(const float *in, int n, double srIn, double srOut, int *outN);
#endif
