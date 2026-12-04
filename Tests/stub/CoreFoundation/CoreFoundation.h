// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

#pragma once
#include <stdint.h>
typedef uint32_t UInt32; typedef int32_t OSStatus; typedef double Float64; typedef float Float32; typedef int64_t CFIndex;
typedef const struct __CFString* CFStringRef; typedef UInt32 CFStringEncoding; typedef unsigned char Boolean;
enum { kCFStringEncodingUTF8 = 0x08000100 }; enum { noErr = 0 };
Boolean CFStringGetCString(CFStringRef, char*, CFIndex, CFStringEncoding); void CFRelease(const void*);
typedef const struct __CFAllocator *CFAllocatorRef; typedef const struct __CFDictionary *CFDictionaryRef;
typedef struct __CFDictionary *CFMutableDictionaryRef; typedef struct __CFArray *CFMutableArrayRef; typedef const struct __CFNumber *CFNumberRef;
typedef struct { int d; } CFArrayCallBacks; typedef struct { int d; } CFDictionaryKeyCallBacks; typedef struct { int d; } CFDictionaryValueCallBacks;
extern const CFArrayCallBacks kCFTypeArrayCallBacks; extern const CFDictionaryKeyCallBacks kCFTypeDictionaryKeyCallBacks;
extern const CFDictionaryValueCallBacks kCFTypeDictionaryValueCallBacks; typedef int CFNumberType; enum { kCFNumberIntType = 9 };
CFMutableArrayRef CFArrayCreateMutable(CFAllocatorRef, CFIndex, const CFArrayCallBacks*); void CFArrayAppendValue(CFMutableArrayRef, const void*);
CFMutableDictionaryRef CFDictionaryCreateMutable(CFAllocatorRef, CFIndex, const CFDictionaryKeyCallBacks*, const CFDictionaryValueCallBacks*);
void CFDictionarySetValue(CFMutableDictionaryRef, const void*, const void*); CFNumberRef CFNumberCreate(CFAllocatorRef, CFNumberType, const void*);
CFStringRef CFStringCreateWithCString(CFAllocatorRef, const char*, CFStringEncoding);
#ifndef CFSTR
#define CFSTR(s) ((CFStringRef)(const void *)(s))
#endif
