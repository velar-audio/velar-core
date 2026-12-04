// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

#pragma once
/* Minimaler Stub für die Syntaxprüfung unter Linux */
#include <CoreFoundation/CoreFoundation.h>
typedef UInt32 MIDIObjectRef, MIDIClientRef, MIDIPortRef, MIDIEndpointRef; typedef unsigned long ItemCount; typedef int32_t SInt32;
typedef uint64_t MIDITimeStamp; typedef unsigned char Byte; typedef unsigned long ByteCount;
typedef struct { MIDITimeStamp timeStamp; uint16_t length; Byte data[256]; } MIDIPacket;
typedef struct { UInt32 numPackets; MIDIPacket packet[1]; } MIDIPacketList;
typedef int32_t MIDINotificationMessageID; enum { kMIDIMsgSetupChanged = 1 };
typedef struct { MIDINotificationMessageID messageID; UInt32 messageSize; } MIDINotification;
typedef void (*MIDINotifyProc)(const MIDINotification*, void*);
typedef void (*MIDIReadProc)(const MIDIPacketList*, void*, void*);
extern CFStringRef kMIDIPropertyDisplayName, kMIDIPropertyUniqueID;
#ifndef CFSTR
#define CFSTR(s) ((CFStringRef)s)
#endif
OSStatus MIDIClientCreate(CFStringRef, MIDINotifyProc, void*, MIDIClientRef*);
OSStatus MIDIInputPortCreate(MIDIClientRef, CFStringRef, MIDIReadProc, void*, MIDIPortRef*);
ItemCount MIDIGetNumberOfSources(void); MIDIEndpointRef MIDIGetSource(ItemCount);
OSStatus MIDIObjectGetStringProperty(MIDIObjectRef, CFStringRef, CFStringRef*);
OSStatus MIDIObjectGetIntegerProperty(MIDIObjectRef, CFStringRef, SInt32*);
OSStatus MIDIPortConnectSource(MIDIPortRef, MIDIEndpointRef, void*); OSStatus MIDIPortDisconnectSource(MIDIPortRef, MIDIEndpointRef);
MIDIPacket *MIDIPacketNext(const MIDIPacket*);
OSStatus MIDIOutputPortCreate(MIDIClientRef, CFStringRef, MIDIPortRef*);
OSStatus MIDISourceCreate(MIDIClientRef, CFStringRef, MIDIEndpointRef*);
OSStatus MIDIDestinationCreate(MIDIClientRef, CFStringRef, MIDIReadProc, void*, MIDIEndpointRef*);
OSStatus MIDIObjectSetIntegerProperty(MIDIObjectRef, CFStringRef, SInt32);
ItemCount MIDIGetNumberOfDestinations(void); MIDIEndpointRef MIDIGetDestination(ItemCount);
MIDIPacket *MIDIPacketListInit(MIDIPacketList*);
MIDIPacket *MIDIPacketListAdd(MIDIPacketList*, ByteCount, MIDIPacket*, MIDITimeStamp, ByteCount, const Byte*);
OSStatus MIDISend(MIDIPortRef, MIDIEndpointRef, const MIDIPacketList*);
OSStatus MIDIReceived(MIDIEndpointRef, const MIDIPacketList*);
