// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* Prüft den MIDI-Parser: Running Status, Realtime mitten in Nachrichten, SysEx, Note-Off als Note-On mit Velocity 0 */
#include "../Sources/CEngine/midi_parse.h"
#include <stdio.h>
#include <string.h>
static char out[1024]; static int pos;
static void emit(uint8_t s, uint8_t a, uint8_t b, void *c){(void)c; pos += snprintf(out+pos, sizeof out-pos, "%02X %d %d|", s, a, b);}
static int check(const char *name, const uint8_t *bytes, int n, const char *expect){
  VCMidiParser p; vc_midi_parser_reset(&p); pos=0; out[0]=0;
  /* Byte für Byte in zwei Paketen zerteilt, um Paketgrenzen zu testen */
  vc_midi_parse(&p, bytes, n/2, emit, 0); vc_midi_parse(&p, bytes+n/2, n-n/2, emit, 0);
  int ok=strcmp(out,expect)==0; printf("  %-40s %s\n", name, ok?"OK":"FEHLER"); if(!ok) printf("    ist: %s\n    soll: %s\n", out, expect); return ok;}
int main(void){ int ok=1; puts("MIDI-Parser:");
  const uint8_t a[]={0xB0,21,64, 0xB0,22,127}; ok&=check("CC Kanal 1", a,sizeof a,"B0 21 64|B0 22 127|");
  const uint8_t b[]={0xB3,7,10, 20,30, 7,127}; ok&=check("Running Status (Kanal 4)", b,sizeof b,"B3 7 10|B3 20 30|B3 7 127|");
  const uint8_t c[]={0x90,60,0xF8,100, 0xFE, 60,0}; ok&=check("Clock/ActiveSense mitten drin", c,sizeof c,"90 60 100|90 60 0|");
  const uint8_t d[]={0xF0,0x7E,0x01,0x02,0xF7, 0xB0,1,2}; ok&=check("SysEx wird übersprungen", d,sizeof d,"B0 1 2|");
  const uint8_t e[]={0xC5,3, 0xE0,0,64, 0x80,61,0}; ok&=check("Program Change, Pitch Bend, Note Off", e,sizeof e,"C5 3 0|E0 0 64|80 61 0|");
  const uint8_t f[]={21,64, 0xB0,21,64}; ok&=check("Daten ohne Status werden ignoriert", f,sizeof f,"B0 21 64|");
  puts(ok?"MIDI OK":"MIDI FEHLER"); return !ok; }
