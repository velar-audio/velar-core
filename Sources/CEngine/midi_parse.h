// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* midi_parse.h – MIDI-1.0-Byte-Parser (Running Status, SysEx und Realtime werden übersprungen) */
#ifndef MIDI_PARSE_H
#define MIDI_PARSE_H
#include <stdint.h>

typedef void (*VCMidiEmit)(uint8_t status, uint8_t data1, uint8_t data2, void *ctx);

typedef struct {
    uint8_t running;      /* aktueller Status (0 = keiner) */
    uint8_t data[2];
    int     need, have;
    int     inSysex;
} VCMidiParser;

void vc_midi_parser_reset(VCMidiParser *p);
/* Zerlegt Bytes in Channel-Voice-Nachrichten und ruft emit für jede vollständige Nachricht auf. */
void vc_midi_parse(VCMidiParser *p, const uint8_t *bytes, int len, VCMidiEmit emit, void *ctx);

#endif
