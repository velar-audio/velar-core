// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

#pragma once
#include <CoreFoundation/CoreFoundation.h>
typedef UInt32 AudioObjectID; typedef UInt32 AudioObjectPropertySelector, AudioObjectPropertyScope, AudioObjectPropertyElement;
typedef struct { AudioObjectPropertySelector mSelector; AudioObjectPropertyScope mScope; AudioObjectPropertyElement mElement; } AudioObjectPropertyAddress;
typedef struct { UInt32 mNumberChannels, mDataByteSize; void* mData; } AudioBuffer;
typedef struct { UInt32 mNumberBuffers; AudioBuffer mBuffers[1]; } AudioBufferList;
typedef struct { Float64 mSampleTime; uint64_t mHostTime; Float64 mRateScalar; uint64_t mWordClockTime; UInt32 mFlags; UInt32 mReserved; } AudioTimeStamp;
enum { kAudioTimeStampSampleTimeValid = 1u << 0, kAudioTimeStampHostTimeValid = 1u << 1 };
typedef OSStatus (*AudioDeviceIOProc)(AudioObjectID, const AudioTimeStamp*, const AudioBufferList*, const AudioTimeStamp*, AudioBufferList*, const AudioTimeStamp*, void*);
typedef AudioDeviceIOProc AudioDeviceIOProcID;
enum { kAudioObjectPropertyElementMain=0, kAudioObjectPropertyElementMaster=0, kAudioObjectSystemObject=1, kAudioObjectUnknown=0,
 kAudioObjectPropertyName=1, kAudioObjectPropertyScopeGlobal=2, kAudioObjectPropertyScopeInput=3, kAudioObjectPropertyScopeOutput=4,
 kAudioDevicePropertyStreamConfiguration=5, kAudioHardwarePropertyDevices=6, kAudioHardwarePropertyDefaultOutputDevice=7,
 kAudioDevicePropertyNominalSampleRate=8, kAudioDevicePropertyBufferFrameSize=9, kAudioDevicePropertyDeviceUID=10,
 kAudioDevicePropertyVolumeScalar=11, kAudioDevicePropertyVolumeDecibels=12, kAudioDevicePropertyMute=13, kAudioDevicePropertyVolumeRangeDecibels=14,
 kAudioDevicePropertyTransportType=15, kAudioDevicePropertyAvailableNominalSampleRates=16,
 kAudioDeviceTransportTypeBluetooth=0x626c7565, kAudioDeviceTransportTypeBluetoothLE=0x626c6561 };
typedef struct { Float64 mMinimum, mMaximum; } AudioValueRange;
Boolean AudioObjectHasProperty(AudioObjectID, const AudioObjectPropertyAddress*);
typedef OSStatus (*AudioObjectPropertyListenerProc)(AudioObjectID, UInt32, const AudioObjectPropertyAddress*, void*);
OSStatus AudioObjectAddPropertyListener(AudioObjectID, const AudioObjectPropertyAddress*, AudioObjectPropertyListenerProc, void*);
OSStatus AudioObjectRemovePropertyListener(AudioObjectID, const AudioObjectPropertyAddress*, AudioObjectPropertyListenerProc, void*);
OSStatus AudioObjectGetPropertyData(AudioObjectID, const AudioObjectPropertyAddress*, UInt32, const void*, UInt32*, void*);
OSStatus AudioObjectGetPropertyDataSize(AudioObjectID, const AudioObjectPropertyAddress*, UInt32, const void*, UInt32*);
OSStatus AudioObjectSetPropertyData(AudioObjectID, const AudioObjectPropertyAddress*, UInt32, const void*, UInt32, const void*);
OSStatus AudioDeviceCreateIOProcID(AudioObjectID, AudioDeviceIOProc, void*, AudioDeviceIOProcID*);
OSStatus AudioDeviceDestroyIOProcID(AudioObjectID, AudioDeviceIOProcID);
OSStatus AudioDeviceStart(AudioObjectID, AudioDeviceIOProcID); OSStatus AudioDeviceStop(AudioObjectID, AudioDeviceIOProcID);
OSStatus AudioHardwareCreateAggregateDevice(CFDictionaryRef, AudioObjectID*); OSStatus AudioHardwareDestroyAggregateDevice(AudioObjectID);
