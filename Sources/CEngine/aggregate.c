// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * aggregate.c – mehrere Ausgabegeräte zu einem privaten Aggregat-Gerät zusammenführen
 *
 * Ein Lautsprechersystem darf Ausgänge verschiedener Geräte benutzen. CoreAudio kann mehrere
 * Geräte nur über ein Aggregat synchron betreiben: gemeinsamer Takt (erstes Gerät), die übrigen
 * Geräte mit Drift-Ausgleich. Die Kanäle liegen hintereinander in der Reihenfolge der Geräte.
 * Das Aggregat ist privat (nur für Velar Core sichtbar, nicht in den Systemeinstellungen)
 * und verschwindet spätestens mit dem Beenden der App.
 */
#include "vcengine.h"
#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static AudioObjectID g_aggregate;

static void seterr(char *err, int len, const char *msg)
{
    if (err && len > 0) snprintf(err, (size_t)len, "%s", msg);
}

static int output_channels(AudioObjectID dev)
{
    AudioObjectPropertyAddress a = { kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput,
                                     kAudioObjectPropertyElementMain };
    UInt32 sz = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &sz) != noErr || sz == 0) return 0;
    char buf[4096];
    if (sz > sizeof buf) return 1;                       /* sehr viele Streams: jedenfalls vorhanden */
    AudioBufferList *bl = (AudioBufferList *)(void *)buf;
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, bl) != noErr) return 0;
    int n = 0;
    for (UInt32 i = 0; i < bl->mNumberBuffers; i++) n += (int)bl->mBuffers[i].mNumberChannels;
    return n;
}

void vc_aggregate_destroy(void)
{
    if (g_aggregate) {
        AudioHardwareDestroyAggregateDevice(g_aggregate);
        g_aggregate = 0;
    }
}

uint32_t vc_aggregate_device(void) { return g_aggregate; }

uint32_t vc_aggregate_create(const char *const *uids, int count, char *err, int errLen)
{
    vc_aggregate_destroy();
    if (!uids || count < 1) { seterr(err, errLen, "No output devices for the system."); return 0; }

    CFMutableArrayRef subs = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFStringRef mainUID = NULL;
    int one = 1;
    CFNumberRef yes = CFNumberCreate(NULL, kCFNumberIntType, &one);
    for (int i = 0; i < count; i++) {
        CFStringRef u = CFStringCreateWithCString(NULL, uids[i], kCFStringEncodingUTF8);
        if (!u) continue;
        CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                             &kCFTypeDictionaryValueCallBacks);
        CFDictionarySetValue(d, CFSTR("uid"), u);                        /* kAudioSubDeviceUIDKey */
        if (i > 0) CFDictionarySetValue(d, CFSTR("drift"), yes);        /* kAudioSubDeviceDriftCompensationKey */
        CFArrayAppendValue(subs, d);
        CFRelease(d);
        if (!mainUID) mainUID = u; else CFRelease(u);
    }

    char uidBuf[96];
    snprintf(uidBuf, sizeof uidBuf, "audio.velar.core.system.%d", (int)getpid());
    CFStringRef aggUID = CFStringCreateWithCString(NULL, uidBuf, kCFStringEncodingUTF8);
    CFMutableDictionaryRef desc = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                            &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(desc, CFSTR("name"), CFSTR("Velar Core System"));   /* kAudioAggregateDeviceNameKey */
    CFDictionarySetValue(desc, CFSTR("uid"), aggUID);                         /* kAudioAggregateDeviceUIDKey */
    CFDictionarySetValue(desc, CFSTR("private"), yes);                        /* kAudioAggregateDeviceIsPrivateKey */
    CFDictionarySetValue(desc, CFSTR("subdevices"), subs);                    /* kAudioAggregateDeviceSubDeviceListKey */
    if (mainUID) {
        CFDictionarySetValue(desc, CFSTR("master"), mainUID);                 /* Haupt-/Taktgerät (MainSubDeviceKey) */
        CFDictionarySetValue(desc, CFSTR("clock"), mainUID);                  /* kAudioAggregateDeviceClockDeviceKey */
    }

    AudioObjectID dev = 0;
    OSStatus st = AudioHardwareCreateAggregateDevice(desc, &dev);
    CFRelease(desc); CFRelease(subs); CFRelease(aggUID); CFRelease(yes);
    if (mainUID) CFRelease(mainUID);
    if (st != noErr || !dev) {
        char msg[160];
        snprintf(msg, sizeof msg, "Could not combine the output devices (error %d).", (int)st);
        seterr(err, errLen, msg);
        return 0;
    }
    g_aggregate = dev;
    for (int i = 0; i < 100 && output_channels(dev) == 0; i++) usleep(20000);   /* bis 2 s bereit werden lassen */
    if (output_channels(dev) == 0) {
        vc_aggregate_destroy();
        seterr(err, errLen, "The combined output device did not become ready.");
        return 0;
    }
    return dev;
}
