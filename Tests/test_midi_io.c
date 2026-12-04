// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* Funktionstest von midi.c gegen eine CoreMIDI-Attrappe. */
#include "../Sources/CEngine/midi.c"
#include <assert.h>
#include <stdlib.h>

/* ---- Attrappe ---- */
CFStringRef kMIDIPropertyDisplayName = (CFStringRef)"name", kMIDIPropertyUniqueID = (CFStringRef)"uid";
typedef struct { MIDIEndpointRef ep; const char *name; SInt32 uid; MIDIReadProc proc; } FakeEP;
static FakeEP srcs[8], dsts[8]; static int nsrc, ndst; static MIDIEndpointRef nextRef = 100;
static MIDIReadProc inPortProc; static void *connRef[512];
static Byte lastSent[8]; static int lastSentLen; static MIDIEndpointRef lastSentTo; static int sentViaVirtual;
static uint8_t got[16][3]; static int ngot;

Boolean CFStringGetCString(CFStringRef s, char *b, CFIndex n, CFStringEncoding e){(void)e; snprintf(b,(size_t)n,"%s",(const char*)s); return 1;}
void CFRelease(const void *p){(void)p;}
OSStatus MIDIClientCreate(CFStringRef n, MIDINotifyProc p, void *r, MIDIClientRef *c){(void)n;(void)p;(void)r;*c=1;return 0;}
OSStatus MIDIInputPortCreate(MIDIClientRef c, CFStringRef n, MIDIReadProc p, void *r, MIDIPortRef *o){(void)c;(void)n;(void)r;inPortProc=p;*o=2;return 0;}
OSStatus MIDIOutputPortCreate(MIDIClientRef c, CFStringRef n, MIDIPortRef *o){(void)c;(void)n;*o=3;return 0;}
OSStatus MIDISourceCreate(MIDIClientRef c, CFStringRef n, MIDIEndpointRef *e){(void)c; srcs[nsrc]=(FakeEP){nextRef,(const char*)n,0,0}; *e=nextRef++; nsrc++; return 0;}
OSStatus MIDIDestinationCreate(MIDIClientRef c, CFStringRef n, MIDIReadProc p, void *r, MIDIEndpointRef *e){(void)c;(void)r; dsts[ndst]=(FakeEP){nextRef,(const char*)n,0,p}; *e=nextRef++; ndst++; return 0;}
static FakeEP *find(MIDIObjectRef o){for(int i=0;i<nsrc;i++) if(srcs[i].ep==o) return &srcs[i]; for(int i=0;i<ndst;i++) if(dsts[i].ep==o) return &dsts[i]; return 0;}
OSStatus MIDIObjectSetIntegerProperty(MIDIObjectRef o, CFStringRef k, SInt32 v){(void)k; find(o)->uid=v; return 0;}
OSStatus MIDIObjectGetIntegerProperty(MIDIObjectRef o, CFStringRef k, SInt32 *v){(void)k; *v=find(o)->uid; return 0;}
OSStatus MIDIObjectGetStringProperty(MIDIObjectRef o, CFStringRef k, CFStringRef *v){(void)k; *v=(CFStringRef)find(o)->name; return 0;}
ItemCount MIDIGetNumberOfSources(void){return (ItemCount)nsrc;} MIDIEndpointRef MIDIGetSource(ItemCount i){return srcs[i].ep;}
ItemCount MIDIGetNumberOfDestinations(void){return (ItemCount)ndst;} MIDIEndpointRef MIDIGetDestination(ItemCount i){return dsts[i].ep;}
OSStatus MIDIPortConnectSource(MIDIPortRef p, MIDIEndpointRef s, void *r){(void)p; connRef[s]=r; return 0;}
OSStatus MIDIPortDisconnectSource(MIDIPortRef p, MIDIEndpointRef s){(void)p; connRef[s]=0; return 0;}
MIDIPacket *MIDIPacketNext(const MIDIPacket *p){return (MIDIPacket*)((const Byte*)p->data + p->length);}
MIDIPacket *MIDIPacketListInit(MIDIPacketList *l){l->numPackets=0; return &l->packet[0];}
MIDIPacket *MIDIPacketListAdd(MIDIPacketList *l, ByteCount sz, MIDIPacket *c, MIDITimeStamp t, ByteCount n, const Byte *d){(void)sz; c->timeStamp=t; c->length=(uint16_t)n; memcpy(c->data,d,n); l->numPackets++; return c;}
OSStatus MIDISend(MIDIPortRef p, MIDIEndpointRef d, const MIDIPacketList *l){(void)p; lastSentTo=d; sentViaVirtual=0; lastSentLen=l->packet[0].length; memcpy(lastSent,l->packet[0].data,(size_t)lastSentLen); return 0;}
OSStatus MIDIReceived(MIDIEndpointRef s, const MIDIPacketList *l){lastSentTo=s; sentViaVirtual=1; lastSentLen=l->packet[0].length; memcpy(lastSent,l->packet[0].data,(size_t)lastSentLen); return 0;}

static void cb(uint8_t s, uint8_t a, uint8_t b, void *c){(void)c; got[ngot][0]=s; got[ngot][1]=a; got[ngot][2]=b; ngot++;}
static void deliver(MIDIReadProc proc, void *srcRef, const Byte *bytes, int n){
  union { MIDIPacketList l; Byte raw[256]; } u; u.l.numPackets=1; u.l.packet[0].length=(uint16_t)n; memcpy(u.l.packet[0].data,bytes,(size_t)n); proc(&u.l,0,srcRef);}
#define CHECK(cond, msg) do{ int _ok=(cond); printf("  %-58s %s\n", msg, _ok?"OK":"FEHLER"); if(!_ok) fails++; }while(0)

int main(void){ int fails=0; puts("MIDI-Ein-/Ausgabe (CoreMIDI-Attrappe):");
  /* ein Hardware-Controller mit Ein- und Ausgang */
  srcs[nsrc++]=(FakeEP){nextRef++,"Launchkey MIDI",100,0};
  dsts[ndst++]=(FakeEP){nextRef++,"Launchkey MIDI",200,0};
  assert(vc_midi_init(cb,0,0)==0);
  CHECK(find(g_virtOut) && strcmp(find(g_virtOut)->name,"Velar Core Out")==0 && find(g_virtOut)->uid==0x52434F31, "virtueller Port „Velar Core Out“ mit fester ID");
  CHECK(find(g_virtIn) && strcmp(find(g_virtIn)->name,"Velar Core In")==0 && find(g_virtIn)->uid==0x52434931, "virtueller Port „Velar Core In“ mit fester ID");
  CHECK(vc_midi_source_count()==1 && strcmp(vc_midi_source_name(0),"Launchkey MIDI")==0, "Quellenliste ohne eigenen Port (keine Schleife)");
  CHECK(vc_midi_dest_count()==1 && vc_midi_dest_uid(0)==200, "Zielliste ohne eigenen Port");
  CHECK(vc_midi_connect(0)==1, "„Alle Eingänge“ verbindet nur fremde Quellen");
  { Byte m[]={0xB0,21,127, 22,5}; deliver(inPortProc, connRef[srcs[0].ep], m, sizeof m); }
  CHECK(ngot==2 && got[0][0]==0xB0 && got[0][1]==21 && got[0][2]==127 && got[1][1]==22 && got[1][2]==5, "Eingang vom Controller inkl. Running Status");
  ngot=0; vc_midi_set_virtual_input(0); { Byte m[]={0x90,60,100}; deliver(dsts[2].proc ? dsts[2].proc : dsts[1].proc, 0, m, 3); }
  CHECK(ngot==0, "virtueller Eingang aus -> ignoriert");
  vc_midi_set_virtual_input(1); { Byte m[]={0x90,60,100}; for(int i=0;i<ndst;i++) if(dsts[i].ep==g_virtIn) deliver(dsts[i].proc,0,m,3); }
  CHECK(ngot==1 && got[0][0]==0x90 && got[0][1]==60, "virtueller Eingang „Velar Core In“ empfängt");
  CHECK(vc_midi_send(0xB0,21,127)==-1, "Rückmeldung aus -> nichts gesendet");
  vc_midi_set_feedback(1,0); vc_midi_send(0xB2,21,127);
  CHECK(sentViaVirtual && lastSentTo==g_virtOut && lastSentLen==3 && lastSent[0]==0xB2 && lastSent[1]==21 && lastSent[2]==127, "Rückmeldung über „Velar Core Out“: B2 15 7F");
  CHECK(vc_midi_set_feedback(2,200)==1, "Ziel „Launchkey MIDI“ gefunden");
  vc_midi_send(0x90,36,0);
  CHECK(!sentViaVirtual && lastSentTo==dsts[0].ep && lastSent[0]==0x90 && lastSent[1]==36 && lastSent[2]==0, "Rückmeldung an Hardware: Note 36 aus (Velocity 0)");
  CHECK(vc_midi_set_feedback(2,999)==0 && vc_midi_send(0xB0,1,1)==-1, "unbekanntes Ziel -> nichts gesendet");
  puts(fails ? "MIDI-I/O FEHLER" : "MIDI-I/O OK"); return fails?1:0; }
