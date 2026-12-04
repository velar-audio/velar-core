// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

#include "midi_parse.h"
#include <string.h>

void vc_midi_parser_reset(VCMidiParser *p) { memset(p, 0, sizeof *p); }

static int data_len(uint8_t status)
{
    switch (status & 0xF0) {
        case 0xC0: case 0xD0: return 1;     /* Program Change, Channel Pressure */
        default:              return 2;     /* Note Off/On, Poly AT, CC, Pitch Bend */
    }
}

void vc_midi_parse(VCMidiParser *p, const uint8_t *bytes, int len, VCMidiEmit emit, void *ctx)
{
    for (int i = 0; i < len; i++) {
        uint8_t b = bytes[i];
        if (b >= 0xF8) continue;                         /* Realtime: Clock, Start, … – Status bleibt */
        if (b >= 0xF0) {                                 /* System Common / SysEx */
            p->running = 0; p->have = 0;
            if (b == 0xF0) p->inSysex = 1;
            else if (b == 0xF7) p->inSysex = 0;
            continue;
        }
        if (b & 0x80) {                                  /* neuer Channel-Status */
            p->inSysex = 0;
            p->running = b;
            p->need = data_len(b);
            p->have = 0;
            continue;
        }
        if (p->inSysex || !p->running) continue;         /* Datenbyte ohne Status */
        p->data[p->have++] = b;
        if (p->have == p->need) {
            emit(p->running, p->data[0], p->need == 2 ? p->data[1] : 0, ctx);
            p->have = 0;                                 /* Running Status bleibt aktiv */
        }
    }
}
