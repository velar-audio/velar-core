// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * midi.c – MIDI über CoreMIDI: Eingang, Rückmeldung (Feedback) und zwei virtuelle Ports.
 *
 *   „Velar Core In“  – virtuelles Ziel: andere Apps (z. B. ein Stream-Deck-Plugin) senden direkt hierher
 *   „Velar Core Out“ – virtuelle Quelle: Velar Core sendet hier den Zustand aller Funktionen
 *
 * Eigene virtuelle Ports werden aus den Listen der Quellen/Ziele herausgehalten,
 * damit keine Rückkopplungsschleife entstehen kann.
 */
#include "vcengine.h"
#include "midi_parse.h"

#include <CoreMIDI/CoreMIDI.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

#define MAXEP 64
#define VIRTUAL_OUT_UID ((SInt32)0x52434F31)   /* 'RCO1' – feste IDs, damit Plugins den Port wiederfinden */
#define VIRTUAL_IN_UID  ((SInt32)0x52434931)   /* 'RCI1' */

static MIDIClientRef        g_client;
static MIDIPortRef          g_inPort, g_outPort;
static MIDIEndpointRef      g_virtOut, g_virtIn;
static VCMidiCallback       g_cb;
static VCMidiSetupCallback  g_setupCb;
static void                *g_ctx;

typedef struct { MIDIEndpointRef ep; char name[128]; int32_t uid; } EndpointInfo;
static EndpointInfo g_src[MAXEP], g_dst[MAXEP];
static int          g_nsrc, g_ndst;

static MIDIEndpointRef g_conn[MAXEP];
static VCMidiParser    g_parser[MAXEP];
static int             g_nconn;

static VCMidiParser    g_virtParser;
static atomic_int      g_virtInEnabled;

static int             g_fbMode;           /* 0 aus, 1 virtueller Port, 2 Ziel */
static MIDIEndpointRef g_fbDest;

static void emit(uint8_t status, uint8_t d1, uint8_t d2, void *ctx)
{
    (void)ctx;
    if (g_cb) g_cb(status, d1, d2, g_ctx);
}

static void parse_list(const MIDIPacketList *list, VCMidiParser *parser)
{
    if (!parser || !list) return;
    const MIDIPacket *pkt = &list->packet[0];
    for (UInt32 i = 0; i < list->numPackets; i++) {
        vc_midi_parse(parser, pkt->data, pkt->length, emit, NULL);
        pkt = MIDIPacketNext(pkt);
    }
}

static void read_proc(const MIDIPacketList *list, void *readRefCon, void *srcRefCon)
{
    (void)readRefCon;
    parse_list(list, (VCMidiParser *)srcRefCon);
}

static void virtual_in_proc(const MIDIPacketList *list, void *readRefCon, void *srcRefCon)
{
    (void)readRefCon; (void)srcRefCon;
    if (atomic_load(&g_virtInEnabled)) parse_list(list, &g_virtParser);
}

static void notify_proc(const MIDINotification *msg, void *refCon)
{
    (void)refCon;
    if (msg && msg->messageID == kMIDIMsgSetupChanged && g_setupCb) g_setupCb(g_ctx);
}

int vc_midi_init(VCMidiCallback cb, VCMidiSetupCallback setupCb, void *ctx)
{
    g_cb = cb; g_setupCb = setupCb; g_ctx = ctx;
    if (g_client) return 0;
    if (MIDIClientCreate(CFSTR("Velar Core"), notify_proc, NULL, &g_client) != noErr) { g_client = 0; return -1; }
    if (MIDIInputPortCreate(g_client, CFSTR("Velar Core Input"), read_proc, NULL, &g_inPort) != noErr) { g_inPort = 0; return -1; }
    MIDIOutputPortCreate(g_client, CFSTR("Velar Core Output"), &g_outPort);

    vc_midi_parser_reset(&g_virtParser);
    if (MIDISourceCreate(g_client, CFSTR("Velar Core Out"), &g_virtOut) == noErr)
        MIDIObjectSetIntegerProperty(g_virtOut, kMIDIPropertyUniqueID, VIRTUAL_OUT_UID);
    else
        g_virtOut = 0;
    if (MIDIDestinationCreate(g_client, CFSTR("Velar Core In"), virtual_in_proc, NULL, &g_virtIn) == noErr)
        MIDIObjectSetIntegerProperty(g_virtIn, kMIDIPropertyUniqueID, VIRTUAL_IN_UID);
    else
        g_virtIn = 0;
    return 0;
}

static void read_endpoint(MIDIEndpointRef ep, EndpointInfo *info)
{
    info->ep = ep;
    info->name[0] = 0;
    CFStringRef name = NULL;
    if (MIDIObjectGetStringProperty(ep, kMIDIPropertyDisplayName, &name) == noErr && name) {
        CFStringGetCString(name, info->name, sizeof info->name, kCFStringEncodingUTF8);
        CFRelease(name);
    }
    SInt32 uid = 0;
    MIDIObjectGetIntegerProperty(ep, kMIDIPropertyUniqueID, &uid);
    info->uid = uid;
}

int vc_midi_source_count(void)
{
    g_nsrc = 0;
    ItemCount n = MIDIGetNumberOfSources();
    for (ItemCount i = 0; i < n && g_nsrc < MAXEP; i++) {
        MIDIEndpointRef ep = MIDIGetSource(i);
        if (!ep || ep == g_virtOut) continue;               /* eigene Rückmeldung nie als Eingang */
        read_endpoint(ep, &g_src[g_nsrc++]);
    }
    return g_nsrc;
}

const char *vc_midi_source_name(int i) { return (i >= 0 && i < g_nsrc) ? g_src[i].name : ""; }
int32_t     vc_midi_source_uid(int i)  { return (i >= 0 && i < g_nsrc) ? g_src[i].uid : 0; }

int vc_midi_dest_count(void)
{
    g_ndst = 0;
    ItemCount n = MIDIGetNumberOfDestinations();
    for (ItemCount i = 0; i < n && g_ndst < MAXEP; i++) {
        MIDIEndpointRef ep = MIDIGetDestination(i);
        if (!ep || ep == g_virtIn) continue;                /* nicht an uns selbst senden */
        read_endpoint(ep, &g_dst[g_ndst++]);
    }
    return g_ndst;
}

const char *vc_midi_dest_name(int i) { return (i >= 0 && i < g_ndst) ? g_dst[i].name : ""; }
int32_t     vc_midi_dest_uid(int i)  { return (i >= 0 && i < g_ndst) ? g_dst[i].uid : 0; }

int vc_midi_connect(int32_t uid)
{
    if (!g_inPort) return -1;
    for (int i = 0; i < g_nconn; i++) MIDIPortDisconnectSource(g_inPort, g_conn[i]);
    g_nconn = 0;
    vc_midi_source_count();
    for (int i = 0; i < g_nsrc && g_nconn < MAXEP; i++) {
        if (uid != 0 && g_src[i].uid != uid) continue;
        vc_midi_parser_reset(&g_parser[g_nconn]);
        if (MIDIPortConnectSource(g_inPort, g_src[i].ep, &g_parser[g_nconn]) == noErr) {
            g_conn[g_nconn++] = g_src[i].ep;
        }
    }
    return g_nconn;
}

void vc_midi_set_virtual_input(int enabled)
{
    if (enabled && !atomic_load(&g_virtInEnabled)) vc_midi_parser_reset(&g_virtParser);
    atomic_store(&g_virtInEnabled, enabled ? 1 : 0);
}

int vc_midi_set_feedback(int mode, int32_t uid)
{
    g_fbDest = 0;
    g_fbMode = 0;
    if (mode == 1) {
        g_fbMode = g_virtOut ? 1 : 0;
        return g_fbMode == 1;
    }
    if (mode == 2) {
        vc_midi_dest_count();
        for (int i = 0; i < g_ndst; i++) {
            if (g_dst[i].uid == uid) { g_fbDest = g_dst[i].ep; g_fbMode = 2; return 1; }
        }
    }
    return 0;
}

int vc_midi_send(uint8_t status, uint8_t data1, uint8_t data2)
{
    if (g_fbMode == 0) return -1;
    union { MIDIPacketList list; Byte raw[256]; } buf;
    MIDIPacket *pkt = MIDIPacketListInit(&buf.list);
    Byte msg[3] = { status, (Byte)(data1 & 0x7F), (Byte)(data2 & 0x7F) };
    int type = status & 0xF0;
    ByteCount len = (type == 0xC0 || type == 0xD0) ? 2 : 3;
    pkt = MIDIPacketListAdd(&buf.list, sizeof buf, pkt, 0, len, msg);
    if (!pkt) return -1;
    if (g_fbMode == 1) return MIDIReceived(g_virtOut, &buf.list) == noErr ? 0 : -1;
    if (g_fbMode == 2 && g_fbDest && g_outPort) return MIDISend(g_outPort, g_fbDest, &buf.list) == noErr ? 0 : -1;
    return -1;
}
