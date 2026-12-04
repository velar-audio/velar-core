#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)
# Testet Faltung, Resampler, Lautheit, Lautheitsangleich, Weichen, Equalizer, Spektrum, Engine (simulierte Audio-Callbacks) und MIDI.
# Läuft auf macOS und Linux. Jeder Übersetzungs- oder Testfehler bricht ab.
set -euo pipefail
cd "$(dirname "$0")/.."
E=Sources/CEngine
INC="-I$E -I$E/include"
LINUX=0
if [ "$(uname)" != "Darwin" ]; then LINUX=1; INC="$INC -ITests/stub"; fi
CC=${CC:-cc}
# dieselben Optimierungen wie im Package.swift, damit die Tests den App-Build abbilden
OPT="-O3 -fno-math-errno -ffp-contract=fast"

build() { local out=$1; shift; $CC $OPT $INC -o "$out" "$@" -lm; }

build /tmp/vc_test_resample  Tests/test_resample.c $E/resample.c;  /tmp/vc_test_resample
build /tmp/vc_test_loudness  Tests/test_loudness.c $E/loudness.c;  /tmp/vc_test_loudness
if [ $LINUX = 1 ]; then
    $CC -std=c11 -fsyntax-only $INC $E/midi.c;                                     echo "midi.c: Syntax OK (Stub)"
    $CC -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra -Werror -fsyntax-only $INC $E/aggregate.c; echo "aggregate.c: Syntax OK (Stub)"
fi
build /tmp/vc_test_xover     Tests/test_xover.c $E/xover.c;        /tmp/vc_test_xover
build /tmp/vc_test_eq        Tests/test_eq.c $E/eq.c;              /tmp/vc_test_eq
build /tmp/vc_test_levelmatch Tests/test_levelmatch.c $E/levelmatch.c $E/eq.c $E/xover.c $E/loudness.c; /tmp/vc_test_levelmatch
build /tmp/vc_test_engine    Tests/test_engine.c $E/xover.c $E/eq.c $E/levelmatch.c $E/convolver.c $E/wav.c $E/resample.c $E/loudness.c
/tmp/vc_test_engine
build /tmp/vc_test_spectrum  Tests/test_spectrum.c;                 /tmp/vc_test_spectrum
build /tmp/vc_test_midi      Tests/test_midi.c $E/midi_parse.c;    /tmp/vc_test_midi
if [ $LINUX = 1 ]; then                                             # CoreMIDI-Attrappe nur unter Linux
    $CC -std=c11 $OPT $INC -o /tmp/vc_test_midi_io Tests/test_midi_io.c $E/midi_parse.c
    /tmp/vc_test_midi_io
fi
echo "Alle Tests bestanden."
