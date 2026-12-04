// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * engine.c – Echtzeit-Engine: virtuelles Gerät (BlackHole) -> Faltung -> echtes Ausgabegerät
 *
 * Threads:
 *  - Eingangs-IOProc (HAL)  : schreibt in Ringpuffer
 *  - Ausgangs-IOProc (HAL)  : liest Ringpuffer, faltet, schreibt aufs Gerät
 *  - Steuerthread (Swift)   : start/stop, Filter installieren, Statistik
 * Filterwechsel: lock-frei über atomare Zeiger, mit Überblendung; alte Filter
 * werden in einer Rückgabe-Queue abgelegt und im Steuerthread freigegeben.
 */
#include "vcengine.h"
#include "convolver.h"
#include "wav.h"
#include "resample.h"
#include "loudness.h"
#include "xover.h"
#include "eq.h"
#include "levelmatch.h"

#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach/mach_time.h>
#endif


static void seterr(char *err, int len, const char *msg)
{
    if (err && len > 0) { snprintf(err, (size_t)len, "%s", msg); }
}

static AudioObjectPropertyAddress addr(AudioObjectPropertySelector s, AudioObjectPropertyScope sc)
{
    AudioObjectPropertyAddress a = { s, sc, kAudioObjectPropertyElementMain };
    return a;
}

/* =====================================================================
 * Geräte
 * ===================================================================== */

#define MAXDEV 128
typedef struct { AudioObjectID id; char name[256]; char uid[256]; int in, out; } DevInfo;
static DevInfo g_dev[MAXDEV];
static int     g_ndev;

static void cfstr_prop(AudioObjectID dev, AudioObjectPropertySelector sel, char *buf, int len)
{
    CFStringRef s = NULL; UInt32 sz = sizeof s;
    AudioObjectPropertyAddress a = addr(sel, kAudioObjectPropertyScopeGlobal);
    buf[0] = 0;
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, &s) == noErr && s) {
        CFStringGetCString(s, buf, len, kCFStringEncodingUTF8);
        CFRelease(s);
    }
}

static int channel_count(AudioObjectID dev, AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyStreamConfiguration, scope);
    UInt32 sz = 0; int n = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &sz) != noErr || sz == 0) return 0;
    AudioBufferList *bl = malloc(sz);
    if (!bl) return 0;
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, bl) == noErr)
        for (UInt32 i = 0; i < bl->mNumberBuffers; i++) n += (int)bl->mBuffers[i].mNumberChannels;
    free(bl);
    return n;
}

int vc_device_count(void)
{
    AudioObjectPropertyAddress a = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    UInt32 sz = 0;
    g_ndev = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &sz) != noErr) return 0;
    AudioObjectID *ids = malloc(sz);
    if (!ids) return 0;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, ids) == noErr) {
        int n = (int)(sz / sizeof(AudioObjectID));
        for (int i = 0; i < n && g_ndev < MAXDEV; i++) {
            DevInfo *d = &g_dev[g_ndev];
            d->id = ids[i];
            cfstr_prop(ids[i], kAudioObjectPropertyName, d->name, sizeof d->name);
            cfstr_prop(ids[i], kAudioDevicePropertyDeviceUID, d->uid, sizeof d->uid);
            d->in  = channel_count(ids[i], kAudioObjectPropertyScopeInput);
            d->out = channel_count(ids[i], kAudioObjectPropertyScopeOutput);
            g_ndev++;
        }
    }
    free(ids);
    return g_ndev;
}

uint32_t    vc_device_id(int i)      { return (i >= 0 && i < g_ndev) ? g_dev[i].id : 0; }
const char *vc_device_name(int i)    { return (i >= 0 && i < g_ndev) ? g_dev[i].name : ""; }
const char *vc_device_uid(int i)     { return (i >= 0 && i < g_ndev) ? g_dev[i].uid : ""; }
int         vc_device_inputs(int i)  { return (i >= 0 && i < g_ndev) ? g_dev[i].in : 0; }
int         vc_device_outputs(int i) { return (i >= 0 && i < g_ndev) ? g_dev[i].out : 0; }

double vc_device_rate(uint32_t dev)
{
    Float64 sr = 0; UInt32 sz = sizeof sr;
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, &sr);
    return sr;
}

int vc_device_set_rate(uint32_t dev, double rate)
{
    if (fabs(vc_device_rate(dev) - rate) < 0.5) return 0;
    Float64 sr = rate;
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    if (AudioObjectSetPropertyData(dev, &a, 0, NULL, sizeof sr, &sr) != noErr) return -1;
    for (int i = 0; i < 75; i++) {              /* bis 1,5 s warten */
        if (fabs(vc_device_rate(dev) - rate) < 0.5) return 0;
        usleep(20000);
    }
    return -1;
}

static VCDevicesCallback g_devCb;
static void            *g_devCtx;

static OSStatus devices_listener(AudioObjectID obj, UInt32 n, const AudioObjectPropertyAddress *a, void *c)
{
    (void)obj; (void)n; (void)a; (void)c;
    if (g_devCb) g_devCb(g_devCtx);
    return noErr;
}

void vc_set_devices_callback(VCDevicesCallback cb, void *ctx)
{
    static int installed;
    g_devCtx = ctx; g_devCb = cb;
    if (!installed) {
        AudioObjectPropertyAddress a = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
        if (AudioObjectAddPropertyListener(kAudioObjectSystemObject, &a, devices_listener, NULL) == noErr) installed = 1;
    }
}

uint32_t vc_default_output(void)
{
    AudioObjectID dev = 0; UInt32 sz = sizeof dev;
    AudioObjectPropertyAddress a = addr(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal);
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, &dev);
    return dev;
}

int vc_set_default_output(uint32_t dev)
{
    AudioObjectID d = dev;
    AudioObjectPropertyAddress a = addr(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal);
    return AudioObjectSetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, sizeof d, &d) == noErr ? 0 : -1;
}

/* =====================================================================
 * WAV & Filter
 * ===================================================================== */

int vc_wav_info(const char *path, VCWavInfo *out)
{
    return wav_probe(path, &out->channels, &out->frames, &out->sampleRate);
}

struct VCFilter { Convolver *L, *R; EqBank *eq; int block; int warmup; int mono; };
/* Faltung (L/R bzw. nur L) ODER Equalizer (eq). Latenz: Faltung genau eine Blocklänge, Equalizer keine. */
static VCFilter g_passthrough;                 /* Sentinel: kein Filter */

#define MAX_IR (1 << 21)

static float *load_ir(const char *path, int ch, int target, int *n, char *err, int errLen)
{
    WavData w; char e[200];
    if (wav_read(path, &w, e, sizeof e)) {
        char msg[512]; snprintf(msg, sizeof msg, "%s: %s", path, e); seterr(err, errLen, msg); return NULL;
    }
    int c = (ch >= 0 && ch < w.channels) ? ch : 0;
    int len = w.frames;
    float *h = NULL;
    if (len < 1) { seterr(err, errLen, "Filter file is empty"); wav_free(&w); return NULL; }
    if (w.sampleRate != target && target > 0) {
        h = vc_resample_ir(w.data[c], len, w.sampleRate, target, &len);
    } else {
        h = malloc(sizeof(float) * len);
        if (h) memcpy(h, w.data[c], sizeof(float) * len);
    }
    wav_free(&w);
    if (!h) { seterr(err, errLen, "Out of memory"); return NULL; }
    if (len > MAX_IR) { free(h); seterr(err, errLen, "Filter is too long (max. 2 million samples)"); return NULL; }
    *n = len;
    return h;
}

/* Lautheitsangleich: Verstärkung (dB), mit der das Filter so laut wird wie ohne Korrektur.
 * Grenzen −12 … +18 dB, damit ein defektes Filter nicht unbegrenzt angehoben wird. */
static float match_db(double powerGain)
{
    if (!(powerGain > 0)) return 0.0f;
    double db = -10.0 * log10(powerGain);
    return (float)(db < -12.0 ? -12.0 : db > 18.0 ? 18.0 : db);
}

static void scale_ir(float *h, int n, float db)
{
    if (db == 0.0f) return;
    const float g = powf(10.0f, db / 20.0f);
    for (int i = 0; i < n; i++) h[i] *= g;
}

VCFilter *vc_filter_create(const char *pathL, int chL, const char *pathR, int chR,
                           int targetRate, int blockSize, char *err, int errLen)
{
    return vc_filter_create_matched(pathL, chL, pathR, chR, targetRate, blockSize, 0, NULL, 0, NULL, err, errLen);
}

float vc_filter_match_db(const char *pathL, int chL, const char *pathR, int chR, int targetRate,
                         const VCSpeaker *weights, int nWeights, char *err, int errLen)
{
    const double sr = targetRate > 0 ? targetRate : 48000.0;
    double sum = 0.0; int files = 0;
    const char *paths[2] = { pathL, pathR }; const int chans[2] = { chL, chR };
    for (int k = 0; k < 2; k++) {
        if (!paths[k]) continue;
        int n = 0;
        float *h = load_ir(paths[k], chans[k], targetRate, &n, err, errLen);
        if (!h) return 0.0f;
        const double g = lm_power_gain(h, n, sr, weights, nWeights);
        free(h);
        if (!(g > 0)) return 0.0f;
        sum += g; files++;
    }
    return files ? match_db(sum / files) : 0.0f;
}

VCFilter *vc_filter_create_matched(const char *pathL, int chL, const char *pathR, int chR,
                                   int targetRate, int blockSize, int levelMatch,
                                   const VCSpeaker *weights, int nWeights, float *appliedDb,
                                   char *err, int errLen)
{
    int nL = 0, nR = 0;
    if (appliedDb) *appliedDb = 0.0f;
    float *hL = load_ir(pathL, chL, targetRate, &nL, err, errLen);
    if (!hL) return NULL;
    float *hR = load_ir(pathR, chR, targetRate, &nR, err, errLen);
    if (!hR) { free(hL); return NULL; }
    if (levelMatch) {                                 /* gleiche Verstärkung für beide Seiten: Balance bleibt */
        const double sr = targetRate > 0 ? targetRate : 48000.0;
        const double gl = lm_power_gain(hL, nL, sr, weights, nWeights), gr = lm_power_gain(hR, nR, sr, weights, nWeights);
        const float db = (gl > 0 && gr > 0) ? match_db(0.5 * (gl + gr)) : 0.0f;
        scale_ir(hL, nL, db); scale_ir(hR, nR, db);
        if (appliedDb) *appliedDb = db;
    }
    VCFilter *f = calloc(1, sizeof *f);
    if (f) {
        f->block = blockSize;
        /* Vorlauf, bis das neue Filter vollständig eingeschwungen ist (max. ~4 s) */
        int longest = nL > nR ? nL : nR;
        f->warmup = longest + blockSize;
        if (f->warmup > (1 << 18)) f->warmup = 1 << 18;
        f->L = conv_create(hL, nL, blockSize);
        f->R = conv_create(hR, nR, blockSize);
        if (!f->L || !f->R) { vc_filter_destroy(f); f = NULL; seterr(err, errLen, "Convolution could not be created"); }
    }
    free(hL); free(hR);
    return f;
}

VCFilter *vc_filter_create_mono(const char *path, int channel, int targetRate, int blockSize, char *err, int errLen)
{
    return vc_filter_create_mono_gain(path, channel, targetRate, blockSize, 0.0f, err, errLen);
}

VCFilter *vc_filter_create_mono_gain(const char *path, int channel, int targetRate, int blockSize, float gainDb,
                                     char *err, int errLen)
{
    int n = 0;
    float *h = load_ir(path, channel, targetRate, &n, err, errLen);
    if (!h) return NULL;
    scale_ir(h, n, gainDb);
    VCFilter *f = calloc(1, sizeof *f);
    if (f) {
        f->block = blockSize; f->mono = 1;
        f->warmup = n + blockSize;
        if (f->warmup > (1 << 18)) f->warmup = 1 << 18;
        f->L = conv_create(h, n, blockSize);
        if (!f->L) { vc_filter_destroy(f); f = NULL; seterr(err, errLen, "Convolution could not be created"); }
    }
    free(h);
    return f;
}

#define EQ_WARMUP 8192                /* neues EQ läuft so lange stumm mit, bevor es eingeblendet wird */

VCFilter *vc_filter_create_eq(const VCEqBand *bandsL, int countL, const VCEqBand *bandsR, int countR,
                              float preampDb, int mono)
{
    VCFilter *f = calloc(1, sizeof *f);
    if (!f) return NULL;
    f->eq = eq_create(mono ? 1 : 2);
    if (!f->eq) { free(f); return NULL; }
    f->mono = mono ? 1 : 0;
    f->block = 0;                                    /* unabhängig von der Blockgröße */
    f->warmup = EQ_WARMUP;
    eq_set(f->eq, 0, bandsL, countL);
    eq_set_preamp(f->eq, 0, preampDb);
    if (!mono) {
        eq_set(f->eq, 1, bandsR, countR);
        eq_set_preamp(f->eq, 1, preampDb);
    }
    return f;
}

void vc_filter_destroy(VCFilter *f)
{
    if (!f || f == &g_passthrough) return;
    conv_destroy(f->L); conv_destroy(f->R);
    eq_free(f->eq);
    free(f);
}

/* =====================================================================
 * Engine-Zustand
 * ===================================================================== */

#define RING_FRAMES 32768
#define MAXF        8192
#define DLY         16384               /* Verzögerung für trockenes Signal (>= Blockgröße) */
#define FADE        2048
#define RQ          64

static float        g_ring[RING_FRAMES * 2];
static atomic_uint  g_wr, g_rd;              /* g_rd = ältestes noch benötigtes Sample (für den Schreiber) */
static atomic_int   g_dropouts;
static atomic_int   g_resetReq;
static int          g_primed;
static unsigned     g_target;                /* Soll-Füllstand des Rings (Audio-Thread; wächst nach Aussetzern) */
static unsigned     g_targetMax, g_hwFrames;
static atomic_uint  g_targetShown;           /* für die Latenzanzeige */
#define RING_MARGIN 32                       /* Vorlauf für die Taps des Taktausgleichs */

/* Aussetzer (Puffer leer): Sicherheitsabstand um einen Puffer vergrößern – so wird ein sehr kleiner
 * Puffer (Ultra Low) von selbst stabil, kostet aber nur dort Latenz, wo es nötig ist. */
static void grow_target(void)
{
    if (g_target + g_hwFrames <= g_targetMax) g_target += g_hwFrames;
    atomic_store_explicit(&g_targetShown, g_target, memory_order_relaxed);
}
static int          g_block = 512;

static _Atomic(VCFilter *) g_pending;
static _Atomic(VCFilter *) g_retired[RQ];
static VCFilter    *g_cur = &g_passthrough, *g_old;
static int          g_fadePos;
static VCFilter    *g_stereoLatest;          /* Steuerthread: zuletzt übergebenes Stereo-Filter (für Live-EQ) */

static atomic_int   g_bypass;
static float        g_bmix;              /* 0 = gefiltert, 1 = trocken (Audio-Thread) */
/* Volle BYPASS-Stellung: Faltungen lesen nur mit (FFT des Eingangs), ohne Ausgabe zu rechnen.
 * Beim Aufheben laufen sie erst eine Blocklänge voll, dann beginnt die Überblendung. */
static int          g_convIdle;          /* Audio-Thread: dieser Block ohne Faltungsausgabe */
static int          g_resumeLeft;        /* Audio-Thread: Samples bis zur Überblendung zurück */
static _Atomic float g_gain = 1.0f;
static float g_gainCur = 1.0f;                      /* geglätteter Pegel (Audio-Thread) */

/* Lautheit */
static Loudness      *g_lufs;
static double         g_lufsRate;
static atomic_int     g_lufsResetReq;
static _Atomic float  g_lufsI = -INFINITY, g_lufsS = -INFINITY, g_lufsM = -INFINITY, g_lufsSec;
static _Atomic float g_peak;

static float g_dL[MAXF], g_dR[MAXF], g_yL[MAXF], g_yR[MAXF], g_oL[MAXF], g_oR[MAXF], g_xL[MAXF], g_xR[MAXF];
static float g_inL[MAXF], g_inR[MAXF];               /* Messsignal: Eingang mit herausgerechneter BlackHole-Lautstärke */

/* ---- BlackHole-Lautstärke aus der Messung herausrechnen ----
 * BlackHole wendet die Systemlautstärke im Treiber an, also bevor das Signal hier ankommt.
 * Der Treiber meldet den Wert in dB (kAudioDevicePropertyVolumeDecibels); dessen Kehrwert wird
 * NUR im Messpfad angewendet, die Wiedergabe bleibt unverändert leiser/lauter. */
static _Atomic float g_compL = 1.0f, g_compR = 1.0f;  /* 1 / angewendete Verstärkung */
static atomic_int    g_measurePaused;                  /* stumm oder 0 % → kein Signal zum Messen */
static atomic_int    g_holdReq;                        /* nach Lautstärkeänderung kurz nicht messen */
static int           g_holdLeft;                       /* Audio-Thread */
static _Atomic float g_inVolDb;                        /* für die Anzeige */
static atomic_int    g_inHasVolume;
static _Atomic float g_inPeak;                        /* Sample-Peak des Eingangs seit letzter Abfrage */
static float g_dlyL[DLY], g_dlyR[DLY];
static unsigned g_dlyPos;

/* ---- Abgriffe für Goniometer und Spektrumanalysator ----
 * Wahlweise vor (PRE = Messsignal) oder nach der Bearbeitung (POST). Je Fenster ein eigener
 * SPSC-Ring (Audio-Thread schreibt, UI liest). Läuft nur, solange das Fenster offen ist. */
#define TAP_FRAMES   (1 << 16)
#define SCOPE_FRAMES TAP_FRAMES
typedef struct {
    float        buf[TAP_FRAMES * 2];
    atomic_uint  wr, rd;
    atomic_int   on, post;
} Tap;
static Tap            g_tapScope, g_tapSpec;
static atomic_int     g_scopeResetReq;
static double         g_corLR, g_corLL, g_corRR;           /* Audio-Thread: integrierte Summen */
static long           g_corSilent;                         /* Audio-Thread: Samples Stille in Folge */
static _Atomic float  g_corr;
static atomic_int     g_corrValid;
#define CORR_TAU 0.3                                      /* Integrationszeit Korrelationsgrad, s */

static AudioObjectID       g_inDev, g_outDev;
static AudioDeviceIOProcID g_inProc, g_outProc;
static int                 g_running;
static VCRateCallback      g_rateCb;
static void               *g_rateCtx;

static void retire(VCFilter *f)
{
    if (!f || f == &g_passthrough) return;
    for (int i = 0; i < RQ; i++) {
        VCFilter *e = NULL;
        if (atomic_compare_exchange_strong(&g_retired[i], &e, f)) return;
    }
    /* Queue voll (sollte nie passieren): lieber ein Leck als ein free() im Audio-Thread */
}

/* =====================================================================
 * Taktausgleich BlackHole → Ausgabegerät
 *
 * BlackHole läuft auf dem Takt des Rechners, das Ausgabegerät auf seinem eigenen Quarz. Typisch
 * weichen beide 5 … 100 ppm voneinander ab. Ohne Ausgleich läuft der Ringpuffer langsam leer oder
 * voll – alle 10 … 60 Minuten gäbe es eine hörbare Lücke oder einen Sprung.
 *
 * Messung: Mit den Zeitstempeln beider Geräte wird die Position im Eingang bestimmt, die gerade
 * „dran“ ist, und mit der Leseposition verglichen (= tatsächliche Latenz, ohne Blockraster).
 * Regelung: langsamer PI-Regler (Eigenfrequenz ~40 s), stellt das Leseverhältnis r ≈ 1 ± Abweichung.
 * Umrechnung: Fraktional-Verzögerung mit gefenstertem sinc (64 Taps, Kaiser β 9, 512 Phasen,
 * linear zwischen den Phasen). Abweichung im Hörbereich < 0,001 dB, Phase < 0,0001 rad.
 * Bei Phase 0 ist das Filter ein reiner Abgriff (bitgenau).
 * ===================================================================== */

#define RS_PHASES  512
#define RS_MAXHALF 32
static float        g_rsTab[2][RS_PHASES + 1][2 * RS_MAXHALF];   /* [0]: 32 je Seite (≤ 50 kHz), [1]: 16 */
static int          g_rsBuilt;
static atomic_int   g_clockSync = 1;            /* Einstellung */
static int          g_rsOn;                     /* Audio-Thread: Ausgleich aktiv */
static int          g_rsHalf = RS_MAXHALF;      /* Audio-Thread: Taps je Seite */
static unsigned     g_rdInt;                    /* Audio-Thread: Lesemitte (ganzzahlig) */
static double       g_mu;                       /* Audio-Thread: Bruchteil 0 … 1 */
static double       g_ratio = 1.0;              /* Audio-Thread: gelesene Eingangs-Samples je Ausgangs-Sample */
static double       g_piI;                      /* Audio-Thread: Integrator (bleibt bei Rate-Wechsel erhalten) */
static double       g_fillAvg, g_fillSet;       /* Audio-Thread: gemittelte Latenz und Sollwert (Samples) */
static double       g_lockTime;                 /* Audio-Thread: Sekunden seit dem Füllen */
static int          g_locked;
static _Atomic float g_ppmShown;
static atomic_int   g_lockedShown;
static double       g_hostFreq = 1e9;           /* Host-Takt (Ticks/s) */

typedef struct { uint64_t host; unsigned wr; } InSnap;   /* Zeitstempel des letzten Eingangsblocks */
static InSnap       g_inSnap[4];
static atomic_uint  g_inSnapSeq;

static double bessel_i0(double x)
{
    double s = 1.0, t = 1.0;
    for (int k = 1; k < 60; k++) { t *= (x / (2.0 * k)) * (x / (2.0 * k)); s += t; if (t < 1e-17 * s) break; }
    return s;
}

static void rs_build(void)
{
    if (g_rsBuilt) return;
    const double beta = 9.0, i0b = bessel_i0(beta);
    for (int v = 0; v < 2; v++) {
        const int M = v == 0 ? RS_MAXHALF : RS_MAXHALF / 2;
        for (int p = 0; p <= RS_PHASES; p++) {
            const double mu = (double)p / RS_PHASES;
            double h[2 * RS_MAXHALF], sum = 0.0;
            for (int k = 0; k < 2 * M; k++) {
                const double t = k - (M - 1) - mu;
                const double sinc = fabs(t) < 1e-12 ? 1.0 : sin(M_PI * t) / (M_PI * t);
                const double r = t / M;
                const double w = fabs(r) < 1.0 ? bessel_i0(beta * sqrt(1.0 - r * r)) / i0b : 0.0;
                h[k] = sinc * w; sum += h[k];
            }
            for (int k = 0; k < 2 * RS_MAXHALF; k++)
                g_rsTab[v][p][k] = k < 2 * M ? (float)(h[k] / sum) : 0.0f;   /* Summe 1: kein Pegelwechsel */
        }
    }
    g_rsBuilt = 1;
}

static double host_ticks_per_second(void)
{
#ifdef __APPLE__
    mach_timebase_info_data_t tb;
    if (mach_timebase_info(&tb) == 0 && tb.numer > 0) return 1e9 * (double)tb.denom / (double)tb.numer;
#endif
    return 1e9;                                  /* Tests: Host-Zeit in ns */
}

void vc_engine_set_clock_sync(int on) { atomic_store(&g_clockSync, on ? 1 : 0); }

float vc_engine_clock_ppm(int *locked)
{
    if (locked) *locked = g_running && atomic_load(&g_lockedShown);
    return atomic_load(&g_ppmShown);
}

/* ---------- AudioBufferList-Helfer ---------- */

static inline float abl_get(const AudioBufferList *bl, int ch, UInt32 frame)
{
    if (bl->mNumberBuffers >= 2) {
        const AudioBuffer *b = &bl->mBuffers[ch < (int)bl->mNumberBuffers ? ch : 0];
        return ((const float *)b->mData)[frame * b->mNumberChannels];
    }
    const AudioBuffer *b = &bl->mBuffers[0];
    UInt32 nc = b->mNumberChannels;
    return ((const float *)b->mData)[frame * nc + (ch < (int)nc ? (UInt32)ch : 0)];
}

static UInt32 abl_frames(const AudioBufferList *bl)
{
    if (bl->mNumberBuffers == 0 || bl->mBuffers[0].mNumberChannels == 0) return 0;
    return bl->mBuffers[0].mDataByteSize / (bl->mBuffers[0].mNumberChannels * (UInt32)sizeof(float));
}

/* ---------- IOProcs ---------- */

static OSStatus input_proc(AudioObjectID dev, const AudioTimeStamp *now,
                           const AudioBufferList *inData, const AudioTimeStamp *inTime,
                           AudioBufferList *outData, const AudioTimeStamp *outTime, void *ctx)
{
    (void)dev; (void)now; (void)outData; (void)outTime; (void)ctx;
    if (!inData || inData->mNumberBuffers == 0) return noErr;
    UInt32 n = abl_frames(inData);
    unsigned wr = atomic_load_explicit(&g_wr, memory_order_relaxed);
    unsigned rd = atomic_load_explicit(&g_rd, memory_order_acquire);
    unsigned space = RING_FRAMES - (wr - rd);
    if (inTime && (inTime->mFlags & kAudioTimeStampHostTimeValid)) {   /* wann das erste Sample aufgenommen wurde */
        unsigned seq = atomic_load_explicit(&g_inSnapSeq, memory_order_relaxed) + 1;
        g_inSnap[seq & 3].host = inTime->mHostTime;
        g_inSnap[seq & 3].wr = wr;
        atomic_store_explicit(&g_inSnapSeq, seq, memory_order_release);
    }
    if (n > space) { atomic_fetch_add(&g_dropouts, 1); n = space; }
    for (UInt32 i = 0; i < n; i++) {
        unsigned idx = ((wr + i) & (RING_FRAMES - 1)) * 2;
        g_ring[idx]     = abl_get(inData, 0, i);
        g_ring[idx + 1] = abl_get(inData, 1, i);
    }
    atomic_store_explicit(&g_wr, wr + n, memory_order_release);
    return noErr;
}

/* Stereo-Korrektur eines Filters inkl. BYPASS (bm: 0 = Korrektur, 1 = trocken). Das trockene Signal
 * hat dieselbe Latenz wie das Filter: Faltung eine Blocklänge (dL/dR), Equalizer und „ohne Filter“ keine. */
static void run_stereo(VCFilter *f, const float *xL, const float *xR, const float *dL, const float *dR,
                       float *yL, float *yR, const float *bm, int n, double sr)
{
    if (f && f != &g_passthrough && !f->eq && g_convIdle) {    /* voller BYPASS: nur mitlesen */
        conv_process_idle(f->L, xL, n);
        conv_process_idle(f->R, xR, n);
        memcpy(yL, dL, sizeof(float) * n);
        memcpy(yR, dR, sizeof(float) * n);
        return;
    }
    if (!f || f == &g_passthrough) {
        memcpy(yL, xL, sizeof(float) * n);
        memcpy(yR, xR, sizeof(float) * n);
        return;
    }
    const float *dryL = dL, *dryR = dR;
    if (f->eq) {
        eq_process(f->eq, 0, xL, yL, n, sr);
        eq_process(f->eq, 1, xR, yR, n, sr);
        dryL = xL; dryR = xR;
    } else {
        conv_process(f->L, xL, yL, n);
        conv_process(f->R, xR, yR, n);
    }
    for (int i = 0; i < n; i++) {
        yL[i] += (dryL[i] - yL[i]) * bm[i];
        yR[i] += (dryR[i] - yR[i]) * bm[i];
    }
}

/* =====================================================================
 * Klangfilter: Low Cut, High Cut, Mono, Mid Fokus
 * Biquads (Butterworth 12 dB/Okt bzw. 1. Ordnung 6 dB/Okt). Beide Ordnungen
 * laufen parallel, damit das Umschalten der Steilheit überblendet werden kann.
 * Alle Schalter werden per Rampe weich ein-/ausgeblendet; Frequenzen gleiten.
 * ===================================================================== */

#define MID_LO_HZ 200.0f
#define MID_HI_HZ 2000.0f

typedef struct { float b0, b1, b2, a1, a2; } BQ;
typedef struct { float z1, z2; } BQS;
typedef struct {
    int    highpass;
    float  curHz;
    double designedHz, designedSr;
    BQ     c1, c2;               /* 6 dB/Okt, 12 dB/Okt */
    BQS    s1[2], s2[2];         /* Zustand je Kanal */
} Stage;

static _Atomic double g_sr = 48000.0;
static _Atomic float  g_lowHz = 40.0f, g_highHz = 16000.0f;
static atomic_int     g_lowOn, g_highOn, g_monoOn, g_midOn;
static atomic_int     g_cutSlope12 = 1, g_midSlope12 = 1;
static atomic_int     g_monoMode;                 /* 0 dual, 1 links, 2 rechts */

static Stage g_stLow = { .highpass = 1 }, g_stHigh = { .highpass = 0 },
             g_stMidHP = { .highpass = 1 }, g_stMidLP = { .highpass = 0 };
static float g_mLow, g_mHigh, g_mMono, g_mMid, g_mCutSlope = 1.0f, g_mMidSlope = 1.0f;
static float g_mMonoL = 1.0f, g_mMonoR = 1.0f;     /* Ziel-Lautsprecher der Mono-Summe */

static inline float bq_run(const BQ *c, BQS *s, float x)
{
    float y = c->b0 * x + s->z1;
    s->z1 = c->b1 * x - c->a1 * y + s->z2;
    s->z2 = c->b2 * x - c->a2 * y;
    return y;
}

static void bq_design(BQ *c, int highpass, int order, double fc, double sr)
{
    if (fc > sr * 0.45) fc = sr * 0.45;
    if (fc < 5.0) fc = 5.0;
    double K = tan(M_PI * fc / sr);
    if (order == 1) {
        double n = 1.0 / (K + 1.0);
        if (highpass) { c->b0 = (float)n;       c->b1 = (float)-n; }
        else          { c->b0 = (float)(K * n); c->b1 = (float)(K * n); }
        c->b2 = 0.0f; c->a1 = (float)((K - 1.0) * n); c->a2 = 0.0f;
    } else {
        const double Q = 0.70710678118654752;
        double n = 1.0 / (1.0 + K / Q + K * K);
        if (highpass) { c->b0 = (float)n; c->b1 = (float)(-2.0 * n); c->b2 = (float)n; }
        else          { c->b0 = (float)(K * K * n); c->b1 = (float)(2.0 * K * K * n); c->b2 = (float)(K * K * n); }
        c->a1 = (float)(2.0 * (K * K - 1.0) * n);
        c->a2 = (float)((1.0 - K / Q + K * K) * n);
    }
}

static void stage_update(Stage *st, float targetHz, double sr)
{
    if (st->curHz <= 0.0f) st->curHz = targetHz;
    else st->curHz *= powf(targetHz / st->curHz, 0.35f);      /* gleitender Übergang */
    if (sr != st->designedSr || fabs(st->curHz / st->designedHz - 1.0) > 1e-4) {
        bq_design(&st->c1, st->highpass, 1, st->curHz, sr);
        bq_design(&st->c2, st->highpass, 2, st->curHz, sr);
        st->designedHz = st->curHz; st->designedSr = sr;
    }
}

static inline float stage_run(Stage *st, int ch, float x, float slope12)
{
    float a = bq_run(&st->c1, &st->s1[ch], x);
    float b = bq_run(&st->c2, &st->s2[ch], x);
    return a + (b - a) * slope12;
}

static void stage_flush(Stage *st)
{
    for (int c = 0; c < 2; c++) {
        BQS *s[2] = { &st->s1[c], &st->s2[c] };
        for (int k = 0; k < 2; k++) {
            if (fabsf(s[k]->z1) < 1e-25f) s[k]->z1 = 0.0f;
            if (fabsf(s[k]->z2) < 1e-25f) s[k]->z2 = 0.0f;
        }
    }
}

static void stage_reset(Stage *st)
{
    int hp = st->highpass;
    memset(st, 0, sizeof *st);
    st->highpass = hp;
}

/* nur den Filterzustand löschen (Koeffizienten bleiben) – für Stufen, die gerade nicht laufen */
static void stage_reset_state(Stage *st)
{
    memset(st->s1, 0, sizeof st->s1);
    memset(st->s2, 0, sizeof st->s2);
}

static inline float ramp_to(float v, float target, float step)
{
    if (v < target) { v += step; if (v > target) v = target; }
    else if (v > target) { v -= step; if (v < target) v = target; }
    return v;
}

static void dsp_reset(void)
{
    stage_reset(&g_stLow); stage_reset(&g_stHigh); stage_reset(&g_stMidHP); stage_reset(&g_stMidLP);
    g_mLow  = (float)atomic_load(&g_lowOn);   g_mHigh = (float)atomic_load(&g_highOn);
    g_mMono = (float)atomic_load(&g_monoOn);  g_mMid  = (float)atomic_load(&g_midOn);
    g_mCutSlope = (float)atomic_load(&g_cutSlope12); g_mMidSlope = (float)atomic_load(&g_midSlope12);
    int mm = atomic_load(&g_monoMode);
    g_mMonoL = mm == 2 ? 0.0f : 1.0f;
    g_mMonoR = mm == 1 ? 0.0f : 1.0f;
}

static void dsp_process(float *L, float *R, int n)
{
    const double sr = atomic_load_explicit(&g_sr, memory_order_relaxed);
    const float tLow = (float)atomic_load(&g_lowOn), tHigh = (float)atomic_load(&g_highOn);
    const float tMono = (float)atomic_load(&g_monoOn), tMid = (float)atomic_load(&g_midOn);
    const float tCut = (float)atomic_load(&g_cutSlope12), tMidS = (float)atomic_load(&g_midSlope12);
    const int   mm = atomic_load(&g_monoMode);
    const float tMonoL = mm == 2 ? 0.0f : 1.0f, tMonoR = mm == 1 ? 0.0f : 1.0f;
    const float step = 1.0f / FADE;

    /* Ruhezustand (alles aus, keine Rampe läuft): nichts zu rechnen. Der Filterzustand bleibt leer,
       damit eine Stufe beim Einschalten ohne Altlasten einblendet. */
    const int runLow  = tLow  != 0.0f || g_mLow  != 0.0f;
    const int runHigh = tHigh != 0.0f || g_mHigh != 0.0f;
    const int runMid  = tMid  != 0.0f || g_mMid  != 0.0f;
    const int runMono = tMono != 0.0f || g_mMono != 0.0f;
    if (!runLow)  stage_reset_state(&g_stLow);
    if (!runHigh) stage_reset_state(&g_stHigh);
    if (!runMid)  { stage_reset_state(&g_stMidHP); stage_reset_state(&g_stMidLP); }
    if (!runLow && !runHigh && !runMid && !runMono) {
        g_mCutSlope = tCut; g_mMidSlope = tMidS; g_mMonoL = tMonoL; g_mMonoR = tMonoR;
        return;
    }
    /* Koeffizienten nur für Stufen, die laufen */
    if (runLow)  stage_update(&g_stLow,  atomic_load_explicit(&g_lowHz, memory_order_relaxed), sr);
    if (runHigh) stage_update(&g_stHigh, atomic_load_explicit(&g_highHz, memory_order_relaxed), sr);
    if (runMid)  { stage_update(&g_stMidHP, MID_LO_HZ, sr); stage_update(&g_stMidLP, MID_HI_HZ, sr); }

    for (int i = 0; i < n; i++) {
        g_mLow = ramp_to(g_mLow, tLow, step);   g_mHigh = ramp_to(g_mHigh, tHigh, step);
        g_mMono = ramp_to(g_mMono, tMono, step); g_mMid = ramp_to(g_mMid, tMid, step);
        g_mCutSlope = ramp_to(g_mCutSlope, tCut, step); g_mMidSlope = ramp_to(g_mMidSlope, tMidS, step);
        g_mMonoL = ramp_to(g_mMonoL, tMonoL, step); g_mMonoR = ramp_to(g_mMonoR, tMonoR, step);

        float l = L[i], r = R[i];

        /* Mono-Summierung: Dual Mono oder nur ein Lautsprecher (True Mono L/R) */
        float m = 0.5f * (l + r);
        l += (m * g_mMonoL - l) * g_mMono;
        r += (m * g_mMonoR - r) * g_mMono;

        float fl, fr;
        if (runLow) {                                          /* Low Cut */
            fl = stage_run(&g_stLow, 0, l, g_mCutSlope); fr = stage_run(&g_stLow, 1, r, g_mCutSlope);
            l += (fl - l) * g_mLow;  r += (fr - r) * g_mLow;
        }
        if (runHigh) {                                         /* High Cut */
            fl = stage_run(&g_stHigh, 0, l, g_mCutSlope); fr = stage_run(&g_stHigh, 1, r, g_mCutSlope);
            l += (fl - l) * g_mHigh; r += (fr - r) * g_mHigh;
        }
        if (runMid) {                                          /* Mid Fokus: Bandpass 200 Hz – 2 kHz */
            fl = stage_run(&g_stMidLP, 0, stage_run(&g_stMidHP, 0, l, g_mMidSlope), g_mMidSlope);
            fr = stage_run(&g_stMidLP, 1, stage_run(&g_stMidHP, 1, r, g_mMidSlope), g_mMidSlope);
            l += (fl - l) * g_mMid;  r += (fr - r) * g_mMid;
        }

        L[i] = l; R[i] = r;
    }
    stage_flush(&g_stLow); stage_flush(&g_stHigh); stage_flush(&g_stMidHP); stage_flush(&g_stMidLP);
}

void vc_engine_set_lowcut(int on, float hz)  { atomic_store(&g_lowHz, hz);  atomic_store(&g_lowOn, on ? 1 : 0); }
void vc_engine_set_highcut(int on, float hz) { atomic_store(&g_highHz, hz); atomic_store(&g_highOn, on ? 1 : 0); }
void vc_engine_set_mono(int on)              { atomic_store(&g_monoOn, on ? 1 : 0); }
void vc_engine_set_midfocus(int on)          { atomic_store(&g_midOn, on ? 1 : 0); }
void vc_engine_set_mono_mode(int mode)       { atomic_store(&g_monoMode, (mode >= 0 && mode <= 2) ? mode : 0); }
void vc_engine_set_slopes(int cut12, int mid12)
{
    atomic_store(&g_cutSlope12, cut12 ? 1 : 0);
    atomic_store(&g_midSlope12, mid12 ? 1 : 0);
}

/* =====================================================================
 * Lautsprechersystem: mehrere Lautsprecher auf frei wählbaren Ausgangskanälen,
 * je mit Quelle (L/R/Mono), Frequenzweiche, eigener Faltung, Pegel, Laufzeit, Polarität.
 *
 * Kette je Lautsprecher:  Programm (nach Pegel, Mono, Low/High Cut, Mid Focus)
 *   → Quelle → Hochpass → Tiefpass → Korrektur: Faltung oder Equalizer (BYPASS überbrückt nur diese)
 *   → Pegel/Polarität/Mute → Laufzeit → Ausgangskanal (mehrere Lautsprecher auf einem Kanal werden addiert)
 * Latenz: faltet mindestens ein Lautsprecher, laufen alle um eine Blocklänge verzögert (gleich lang);
 * Equalizer allein erzeugen keine Latenz.
 * Konfigurationswechsel: Blende aus → neues System (Weiche sofort mit Zielwerten) → Blende ein.
 * ===================================================================== */

#define SPK_DLY   32768                 /* max. Laufzeit je Lautsprecher (100 ms bei 192 kHz = 19200) */
#define SYS_FADE  1024                  /* Blende beim Systemwechsel (≈ 21 ms bei 48 kHz) */
#define DLY_FADE  1024                  /* Überblendung bei Laufzeitänderung */

typedef struct {
    int           count;
    int           outCh[VC_MAX_SPEAKERS], src[VC_MAX_SPEAKERS];
    VCFilter     *filter[VC_MAX_SPEAKERS];                 /* Besitz; NULL = ohne Korrektur (Faltung oder EQ) */
    VCFilter     *global;                                  /* Besitz; Stereo-Korrektur vor der Weiche, NULL = keine */
    int           anyConv;                                 /* mind. ein Lautsprecher faltet → gleiche Latenz für alle */
    atomic_int    hpType[VC_MAX_SPEAKERS], lpType[VC_MAX_SPEAKERS], invert[VC_MAX_SPEAKERS], mute[VC_MAX_SPEAKERS];
    _Atomic float hpHz[VC_MAX_SPEAKERS], lpHz[VC_MAX_SPEAKERS], gainLin[VC_MAX_SPEAKERS], delayMs[VC_MAX_SPEAKERS];
} SysConfig;

typedef struct {
    XOFilter hp, lp;
    XOState  hpS[XO_MAX_SECT], lpS[XO_MAX_SECT];
    int      hpType, lpType;
    double   hpHz, lpHz;                /* aktuelle (gleitende) Trennfrequenzen */
    double   xoSr;
    int      switching;                 /* Weichentyp wechselt: erst ausblenden */
    float    level, gain;
    float    dly[SPK_DLY];
    unsigned dlyPos;
    int      delayCur, delayNew, delayFade;
    float    dry[DLY];                  /* ohne Faltung / BYPASS: um eine Blocklänge verzögert (gleiche Latenz) */
    unsigned dryPos;
} SpkState;

static SysConfig            *g_sysLatest;                  /* Steuerthread */
static _Atomic(SysConfig *)  g_sysPending;
static _Atomic(SysConfig *)  g_sysRetired[RQ];
static SysConfig            *g_sys;                        /* Audio-Thread: aktiv, NULL = Stereo */
static float                 g_master;                     /* Audio-Thread: Blende 0..1 */
static SpkState              g_spk[VC_MAX_SPEAKERS];
static float g_sp[MAXF], g_sd[MAXF], g_sc[MAXF], g_se[MAXF], g_bm[MAXF], g_mf[MAXF];
static float g_out[VC_MAX_OUTPUTS][MAXF];

static void sys_free(SysConfig *c)
{
    if (!c) return;
    for (int k = 0; k < VC_MAX_SPEAKERS; k++) vc_filter_destroy(c->filter[k]);
    vc_filter_destroy(c->global);
    free(c);
}

static void retire_sys(SysConfig *c)
{
    if (!c) return;
    for (int i = 0; i < RQ; i++) {
        SysConfig *e = NULL;
        if (atomic_compare_exchange_strong(&g_sysRetired[i], &e, c)) return;
    }
}

static int delay_samples(float ms, double sr)
{
    int d = (int)lround(ms * 0.001 * sr);
    return d < 0 ? 0 : d > SPK_DLY - 1 ? SPK_DLY - 1 : d;
}

static inline void flush_denormal(double *z) { if (fabs(*z) < 1e-30) *z = 0.0; }

/* Trennfrequenz gleitet in wenigen Blöcken zum Ziel (kein Zippern beim Verstellen) */
static inline double glide(double cur, double target)
{
    if (!(cur > 0.0) || !(target > 0.0)) return target;
    double v = cur * pow(target / cur, 0.35);
    return fabs(v / target - 1.0) < 1e-4 ? target : v;
}

/* Audio-Thread: Lautsprecher k für ein neu übernommenes System vorbereiten */
static void spk_reset(const SysConfig *c, int k, double sr)
{
    SpkState *sp = &g_spk[k];
    sp->hpType = atomic_load(&c->hpType[k]); sp->lpType = atomic_load(&c->lpType[k]);
    sp->hpHz = atomic_load(&c->hpHz[k]);     sp->lpHz = atomic_load(&c->lpHz[k]);
    xo_design(&sp->hp, sp->hpType, 1, sp->hpHz, sr);      /* Weiche sofort mit Zielwerten – kein Gleiten von „aus“ */
    xo_design(&sp->lp, sp->lpType, 0, sp->lpHz, sr);
    sp->xoSr = sr;
    memset(sp->hpS, 0, sizeof sp->hpS); memset(sp->lpS, 0, sizeof sp->lpS);
    sp->switching = 0;
    sp->level = 1.0f;
    float g = atomic_load(&c->gainLin[k]);
    sp->gain = atomic_load(&c->mute[k]) ? 0.0f : atomic_load(&c->invert[k]) ? -g : g;
    memset(sp->dly, 0, sizeof sp->dly); sp->dlyPos = 0;
    sp->delayCur = sp->delayNew = delay_samples(atomic_load(&c->delayMs[k]), sr); sp->delayFade = 0;
    memset(sp->dry, 0, sizeof sp->dry); sp->dryPos = 0;
}

/* Audio-Thread: einen Lautsprecher rechnen und auf seinen Ausgangskanal addieren */
static void spk_process(const SysConfig *c, int k, const float *pL, const float *pR, UInt32 n, double sr)
{
    SpkState *sp = &g_spk[k];
    const int src = c->src[k];
    for (UInt32 i = 0; i < n; i++)
        g_sp[i] = src == 0 ? pL[i] : src == 1 ? pR[i] : 0.5f * (pL[i] + pR[i]);

    /* Weiche: Typwechsel mit kurzer Ausblendung, Frequenzen gleiten */
    const int hpT = atomic_load_explicit(&c->hpType[k], memory_order_relaxed);
    const int lpT = atomic_load_explicit(&c->lpType[k], memory_order_relaxed);
    const double hpHz = atomic_load_explicit(&c->hpHz[k], memory_order_relaxed);
    const double lpHz = atomic_load_explicit(&c->lpHz[k], memory_order_relaxed);
    if (hpT != sp->hpType || lpT != sp->lpType) sp->switching = 1;
    if (sp->switching && sp->level <= 0.0f) {
        sp->hpType = hpT; sp->lpType = lpT; sp->hpHz = hpHz; sp->lpHz = lpHz;
        xo_design(&sp->hp, hpT, 1, hpHz, sr); xo_design(&sp->lp, lpT, 0, lpHz, sr);
        sp->xoSr = sr;
        memset(sp->hpS, 0, sizeof sp->hpS); memset(sp->lpS, 0, sizeof sp->lpS);
        sp->switching = 0;
    } else if (!sp->switching) {
        double h = glide(sp->hpHz, hpHz), l = glide(sp->lpHz, lpHz);
        const int rateChanged = sr != sp->xoSr;
        if (h != sp->hpHz || rateChanged) xo_design(&sp->hp, sp->hpType, 1, h, sr);
        if (l != sp->lpHz || rateChanged) xo_design(&sp->lp, sp->lpType, 0, l, sr);
        sp->hpHz = h; sp->lpHz = l; sp->xoSr = sr;
    }
    for (UInt32 i = 0; i < n; i++)
        g_sp[i] = (float)xo_run(&sp->lp, sp->lpS, xo_run(&sp->hp, sp->hpS, g_sp[i]));
    for (int q = 0; q < XO_MAX_SECT; q++) {                  /* Denormale vermeiden */
        flush_denormal(&sp->hpS[q].z1); flush_denormal(&sp->hpS[q].z2);
        flush_denormal(&sp->lpS[q].z1); flush_denormal(&sp->lpS[q].z2);
    }

    VCFilter *f = c->filter[k];
    const float *pre = g_sp;                                 /* Signal vor der (gemeinsamen) Latenz */
    if (f && f->eq) {
        /* Equalizer des Lautsprechers (ohne Latenz); BYPASS blendet auf das Signal nach der Weiche */
        eq_process(f->eq, 0, g_sp, g_se, (int)n, sr);
        for (UInt32 i = 0; i < n; i++) g_se[i] += (g_sp[i] - g_se[i]) * g_bm[i];
        pre = g_se;
    }
    if (c->anyConv) {
        /* um eine Blocklänge verzögert (= Latenz der Faltung) – nur nötig, wenn irgendein Lautsprecher faltet */
        for (UInt32 i = 0; i < n; i++) {
            sp->dry[sp->dryPos & (DLY - 1)] = pre[i];
            g_sd[i] = sp->dry[(sp->dryPos - (unsigned)g_block) & (DLY - 1)];
            sp->dryPos++;
        }
        /* Faltung des Lautsprechers; BYPASS blendet auf den trockenen Zweig – die Weiche bleibt aktiv */
        if (f && !f->eq && f->L && g_convIdle) {
            conv_process_idle(f->L, g_sp, (int)n);           /* voller BYPASS: nur mitlesen */
            memcpy(g_sc, g_sd, sizeof(float) * n);
        } else if (f && !f->eq && f->L) {
            conv_process(f->L, g_sp, g_sc, (int)n);
            for (UInt32 i = 0; i < n; i++) g_sc[i] += (g_sd[i] - g_sc[i]) * g_bm[i];
        } else {
            memcpy(g_sc, g_sd, sizeof(float) * n);
        }
    } else {
        memcpy(g_sc, pre, sizeof(float) * n);                /* keine Faltung: ohne Zusatzlatenz */
    }

    /* Pegel, Polarität, Mute, Laufzeit → Ausgangskanal */
    const float gl = atomic_load_explicit(&c->gainLin[k], memory_order_relaxed);
    const float gTarget = atomic_load_explicit(&c->mute[k], memory_order_relaxed) ? 0.0f
                        : atomic_load_explicit(&c->invert[k], memory_order_relaxed) ? -gl : gl;
    const float lTarget = sp->switching ? 0.0f : 1.0f;
    const int dTarget = delay_samples(atomic_load_explicit(&c->delayMs[k], memory_order_relaxed), sr);
    if (dTarget != sp->delayCur && !sp->delayFade) { sp->delayNew = dTarget; sp->delayFade = 1; }
    const int ch = c->outCh[k];
    float *out = (ch >= 0 && ch < VC_MAX_OUTPUTS) ? g_out[ch] : NULL;
    for (UInt32 i = 0; i < n; i++) {
        sp->gain += (gTarget - sp->gain) * 0.002f;
        sp->level = ramp_to(sp->level, lTarget, 1.0f / 256.0f);
        sp->dly[sp->dlyPos & (SPK_DLY - 1)] = g_sc[i] * sp->gain * sp->level;
        float y = sp->dly[(sp->dlyPos - (unsigned)sp->delayCur) & (SPK_DLY - 1)];
        if (sp->delayFade) {
            float t = (float)sp->delayFade / DLY_FADE;
            float y2 = sp->dly[(sp->dlyPos - (unsigned)sp->delayNew) & (SPK_DLY - 1)];
            y += (y2 - y) * t;
            if (++sp->delayFade > DLY_FADE) { sp->delayCur = sp->delayNew; sp->delayFade = 0; }
        }
        sp->dlyPos++;
        if (out) out[i] += y;
    }
    if (fabsf(gTarget - sp->gain) < 1e-4f * fabsf(gTarget)) sp->gain = gTarget;   /* einrasten */
}

/* Samples in den Ring eines Abgriffs; ist er voll (UI liest nicht), werden neue verworfen (Audio-Thread) */
static void tap_write(Tap *t, const float *L, const float *R, UInt32 n)
{
    unsigned wr = atomic_load_explicit(&t->wr, memory_order_relaxed);
    unsigned rd = atomic_load_explicit(&t->rd, memory_order_acquire);
    unsigned space = TAP_FRAMES - (wr - rd);
    UInt32 m = n < space ? n : space;
    for (UInt32 i = 0; i < m; i++) {
        unsigned idx = ((wr + i) & (TAP_FRAMES - 1)) * 2;
        t->buf[idx] = L[i]; t->buf[idx + 1] = R[i];
    }
    atomic_store_explicit(&t->wr, wr + m, memory_order_release);
}

/* Neueste Samples seit dem letzten Lesen (UI-Thread) */
static int tap_read(Tap *t, float *dst, int maxFrames)
{
    if (!dst || maxFrames <= 0) return 0;
    unsigned wr = atomic_load_explicit(&t->wr, memory_order_acquire);
    unsigned rd = atomic_load_explicit(&t->rd, memory_order_relaxed);
    unsigned avail = wr - rd;
    if (avail > (unsigned)maxFrames) { rd = wr - (unsigned)maxFrames; avail = (unsigned)maxFrames; }  /* nur die neuesten */
    for (unsigned i = 0; i < avail; i++) {
        unsigned idx = ((rd + i) & (TAP_FRAMES - 1)) * 2;
        dst[2 * i] = t->buf[idx]; dst[2 * i + 1] = t->buf[idx + 1];
    }
    atomic_store_explicit(&t->rd, rd + avail, memory_order_release);
    return (int)avail;
}

static void tap_flush(Tap *t)
{
    atomic_store_explicit(&t->rd, atomic_load_explicit(&t->wr, memory_order_acquire), memory_order_release);
}

/* Goniometer-Abgriff + Korrelationsgrad (Audio-Thread) */
static void scope_tap(const float *L, const float *R, UInt32 n)
{
    if (atomic_exchange_explicit(&g_scopeResetReq, 0, memory_order_relaxed)) {
        g_corLR = g_corLL = g_corRR = 0.0; g_corSilent = 0;
    }
    tap_write(&g_tapScope, L, R, n);
    double sLR = 0.0, sLL = 0.0, sRR = 0.0;
    for (UInt32 i = 0; i < n; i++) {
        const float l = L[i], r = R[i];
        sLR += (double)l * r; sLL += (double)l * l; sRR += (double)r * r;
    }

    /* Korrelationsgrad r = Σ L·R / √(Σ L² · Σ R²), exponentiell integriert (τ = 0,3 s) */
    double sr = atomic_load_explicit(&g_sr, memory_order_relaxed);
    if (sr <= 0) sr = 48000.0;
    const double a = exp(-(double)n / (CORR_TAU * sr));     /* je Block */
    g_corLR = g_corLR * a + sLR; g_corLL = g_corLL * a + sLL; g_corRR = g_corRR * a + sRR;
    /* Stille (unter -90 dBFS) länger als 250 ms: keine Anzeige */
    if ((sLL + sRR) / (2.0 * (n > 0 ? n : 1)) < 1e-9) g_corSilent += n; else g_corSilent = 0;
    const int silent = g_corSilent > (long)(0.25 * sr);
    if (silent) g_corLR = g_corLL = g_corRR = 0.0;
    float corr = 0.0f; int valid = 0;
    if (!silent && g_corLL + g_corRR > 0.0) {
        valid = 1;
        const double den = g_corLL * g_corRR;
        if (den > 1e-12 * (g_corLL + g_corRR) * (g_corLL + g_corRR)) {
            double c = g_corLR / sqrt(den);
            corr = (float)(c > 1.0 ? 1.0 : c < -1.0 ? -1.0 : c);
        }                                                  /* nur ein Kanal: 0 */
    }
    atomic_store_explicit(&g_corr, corr, memory_order_relaxed);
    atomic_store_explicit(&g_corrValid, valid, memory_order_relaxed);
}

static float g_rawL[MAXF], g_rawR[MAXF];
/* Messsignal: genau die BlackHole-Samples, die in diesem Block durchlaufen – vor dem Taktausgleich,
 * also unverändert (Sample-Peak und LUFS wie am Eingang). Mit Ausgleich können es n ± 1 sein. */
#define MEASF (MAXF + 64)
static float  g_measL[MEASF], g_measR[MEASF];
static UInt32 g_measN;

/* Eingang lesen ohne Taktausgleich (ganzzahlig, bitgenau). Rückgabe: gültige Samples */
static UInt32 read_plain(UInt32 n)
{
    unsigned wr = atomic_load_explicit(&g_wr, memory_order_acquire);
    unsigned rd = atomic_load_explicit(&g_rd, memory_order_relaxed);
    unsigned fill = wr - rd;

    if (fill > g_target * 4) { rd = wr - g_target; fill = g_target; atomic_fetch_add(&g_dropouts, 1); }
    if (!g_primed) {
        if (fill >= g_target) g_primed = 1;
        else fill = 0;
    }
    UInt32 take = fill < n ? fill : n;
    if (g_primed && take < n) { atomic_fetch_add(&g_dropouts, 1); g_primed = 0; grow_target(); }
    for (UInt32 i = 0; i < take; i++) {
        unsigned idx = ((rd + i) & (RING_FRAMES - 1)) * 2;
        g_rawL[i] = g_measL[i] = g_ring[idx]; g_rawR[i] = g_measR[i] = g_ring[idx + 1];
    }
    g_measN = take;
    atomic_store_explicit(&g_rd, rd + take, memory_order_release);
    return take;
}

static void rs_unlock(void) { g_locked = 0; g_lockTime = 0.0; atomic_store_explicit(&g_lockedShown, 0, memory_order_relaxed); }

/* Eingang lesen mit Taktausgleich. tOut: Host-Zeit, zu der das erste Sample dieses Blocks erklingt (< 0 = unbekannt) */
static UInt32 read_sync(UInt32 n, double tOut)
{
    const unsigned wr = atomic_load_explicit(&g_wr, memory_order_acquire);
    const double sr = atomic_load_explicit(&g_sr, memory_order_relaxed) > 0 ? atomic_load_explicit(&g_sr, memory_order_relaxed) : 48000.0;
    g_rsHalf = sr > 50000.0 ? RS_MAXHALF / 2 : RS_MAXHALF;     /* ab 88,2 kHz reichen 32 Taps für dieselbe Güte */
    const int M = g_rsHalf;

    if (!g_primed) {
        unsigned rd = atomic_load_explicit(&g_rd, memory_order_relaxed);
        if (wr - rd < g_target + (unsigned)M) { g_measN = 0; return 0; }   /* noch nicht genug: Stille */
        g_rdInt = wr - g_target; g_mu = 0.0; g_primed = 1;
        rs_unlock();
    }
    const long avail = (long)(wr - g_rdInt);                       /* von der Lesemitte bis zum neuesten Sample */
    const double need = g_mu + (double)n * g_ratio;
    if (avail > (long)g_target * 4) {                              /* weit zu voll: springen (Notfall) */
        g_rdInt = wr - g_target; g_mu = 0.0; rs_unlock();
        atomic_fetch_add(&g_dropouts, 1);
    } else if (avail < (long)ceil(need) + M + 1) {                 /* leer: neu füllen */
        atomic_fetch_add(&g_dropouts, 1);
        g_primed = 0;
        grow_target();
        g_measN = 0;
        atomic_store_explicit(&g_rd, g_rdInt - (unsigned)(M - 1), memory_order_release);
        return 0;
    }

    /* tatsächliche Latenz in Samples: Eingangsposition zur Abspielzeit minus Leseposition */
    double fill = (double)(long)(wr - g_rdInt) - g_mu;
    int stamped = 0;
    if (tOut >= 0.0) {
        unsigned seq = atomic_load_explicit(&g_inSnapSeq, memory_order_acquire);
        if (seq) {
            const InSnap snap = g_inSnap[seq & 3];
            const double fluidW = (double)(long)(snap.wr - g_rdInt) + (tOut - (double)snap.host) * sr / g_hostFreq;
            if (fabs(fluidW - fill) < (double)g_target * 4) { fill = fluidW - g_mu; stamped = 1; }
        }
    }
    /* Regler: Mittelung τ = 1 s, nach 1 s Sollwert übernehmen, dann PI (ωn ≈ 2π/40 s, ζ ≈ 0,9).
       Ohne Zeitstempel springt der Füllstand im Blockraster: dann 16-mal langsamer (τ 16 s, ωn ≈ 2π/160 s). */
    const double dt = (double)n / sr;
    const double tau = stamped ? 1.0 : 16.0, slow = stamped ? 1.0 : 1.0 / 16.0;
    if (g_lockTime == 0.0) g_fillAvg = fill;
    g_fillAvg += (fill - g_fillAvg) * (dt < tau ? dt / tau : 1.0);
    g_lockTime += dt;
    if (!g_locked && g_lockTime >= tau) {
        g_fillSet = g_fillAvg; g_locked = 1;
        atomic_store_explicit(&g_lockedShown, 1, memory_order_relaxed);
    }
    if (g_locked) {
        const double e = g_fillAvg - g_fillSet;
        g_piI += (0.0247 / sr) * slow * slow * e * dt;
        if (g_piI > 0.002) g_piI = 0.002; else if (g_piI < -0.002) g_piI = -0.002;
        double u = (0.283 / sr) * slow * e + g_piI;
        if (u > 0.003) u = 0.003; else if (u < -0.003) u = -0.003;
        g_ratio = 1.0 + u;
        atomic_store_explicit(&g_ppmShown, (float)(g_piI * 1e6), memory_order_relaxed);
    }

    /* Fraktional-Verzögerung je Ausgangs-Sample (Koeffizienten linear zwischen zwei Phasen) */
    float (*tab)[2 * RS_MAXHALF] = g_rsTab[M == RS_MAXHALF ? 0 : 1];
    float c[2 * RS_MAXHALF];
    UInt32 m = 0;
    for (UInt32 i = 0; i < n; i++) {
        const double ph = g_mu * RS_PHASES;
        int p = (int)ph;
        if (p >= RS_PHASES) p = RS_PHASES - 1;
        const float t = (float)(ph - p);
        const float *a = tab[p], *b = tab[p + 1];
        const float *h = a;
        if (t != 0.0f) {                                           /* bei Phase genau 0: Tabelle direkt (bitgenau) */
            for (int k = 0; k < 2 * M; k++) c[k] = a[k] + t * (b[k] - a[k]);
            h = c;
        }
        float l, r;
        const unsigned start = (g_rdInt - (unsigned)(M - 1)) & (RING_FRAMES - 1);
        if (start + 2u * (unsigned)M <= RING_FRAMES) {             /* üblich: Fenster am Stück, 2 Teilsummen je Kanal */
            const float *x = &g_ring[start * 2];
            float l0 = 0.0f, l1 = 0.0f, r0 = 0.0f, r1 = 0.0f;
            for (int k = 0; k < 2 * M; k += 2) {
                l0 += h[k] * x[2 * k];         r0 += h[k] * x[2 * k + 1];
                l1 += h[k + 1] * x[2 * k + 2]; r1 += h[k + 1] * x[2 * k + 3];
            }
            l = l0 + l1; r = r0 + r1;
        } else {                                                   /* Fenster über das Ringende */
            l = 0.0f; r = 0.0f;
            for (int k = 0; k < 2 * M; k++) {
                const unsigned idx = ((start + (unsigned)k) & (RING_FRAMES - 1)) * 2;
                l += h[k] * g_ring[idx]; r += h[k] * g_ring[idx + 1];
            }
        }
        g_rawL[i] = l; g_rawR[i] = r;
        g_mu += g_ratio;
        const int adv = (int)g_mu;
        g_mu -= adv;
        for (int a = 0; a < adv && m < MEASF; a++, m++) {           /* durchlaufene Eingangs-Samples fürs Messen */
            const unsigned idx = ((g_rdInt + (unsigned)a) & (RING_FRAMES - 1)) * 2;
            g_measL[m] = g_ring[idx]; g_measR[m] = g_ring[idx + 1];
        }
        g_rdInt += (unsigned)adv;
    }
    g_measN = m;
    atomic_store_explicit(&g_rd, g_rdInt - (unsigned)(M - 1), memory_order_release);   /* Verlauf für die Taps behalten */
    return n;
}

static void process_chunk(AudioBufferList *out, UInt32 offset, UInt32 n, double tOut)
{
    if (atomic_exchange(&g_resetReq, 0)) {
        atomic_store_explicit(&g_rd, atomic_load(&g_wr), memory_order_release);
        g_primed = 0;
    }
    /* Taktausgleich ein-/ausschalten: nahtlos an derselben Stelle weiterlesen */
    const int wantSync = atomic_load_explicit(&g_clockSync, memory_order_relaxed);
    if (wantSync != g_rsOn) {
        if (wantSync) { g_rdInt = atomic_load_explicit(&g_rd, memory_order_relaxed); g_mu = 0.0; g_ratio = 1.0; rs_unlock(); }
        else {
            atomic_store_explicit(&g_rd, g_rdInt, memory_order_release); g_ratio = 1.0;
            atomic_store_explicit(&g_ppmShown, 0.0f, memory_order_relaxed); rs_unlock();
        }
        g_rsOn = wantSync;
    }
    g_measN = 0;
    const UInt32 take = g_rsOn ? read_sync(n, tOut) : read_plain(n);

    const float gain = atomic_load_explicit(&g_gain, memory_order_relaxed);
    const float compL = atomic_load_explicit(&g_compL, memory_order_relaxed);
    const float compR = atomic_load_explicit(&g_compR, memory_order_relaxed);
    if (atomic_exchange(&g_holdReq, 0)) g_holdLeft = (int)(0.1 * atomic_load(&g_sr));   /* 100 ms */
    const int measure = !atomic_load(&g_measurePaused) && g_holdLeft <= 0;
    if (g_holdLeft > 0) g_holdLeft -= (int)n;
    float inPeak = 0.0f;
    for (UInt32 i = 0; i < n; i++) {
        g_gainCur += (gain - g_gainCur) * 0.002f;          /* ~10 ms, keine Stufen bei MIDI-Pegel */
        float l = 0.0f, r = 0.0f;
        if (i < take) { l = g_rawL[i]; r = g_rawR[i]; }
        g_inL[i] = l * compL; g_inR[i] = r * compR;          /* PRE-Signal wie bei 100 % (Goniometer, Analyzer) */
        g_xL[i] = l * g_gainCur;                          /* ab hier beginnt die Bearbeitung */
        g_xR[i] = r * g_gainCur;
        /* trockenes Signal um genau eine Blocklänge verzögern (= Latenz der Faltung) */
        g_dlyL[g_dlyPos & (DLY - 1)] = g_xL[i];
        g_dlyR[g_dlyPos & (DLY - 1)] = g_xR[i];
        g_dL[i] = g_dlyL[(g_dlyPos - (unsigned)g_block) & (DLY - 1)];
        g_dR[i] = g_dlyR[(g_dlyPos - (unsigned)g_block) & (DLY - 1)];
        g_dlyPos++;
    }
    /* float-Gleiten bleibt ~3e-5 vor dem Ziel stehen: einrasten (0 dB = bitgenau unverändert) */
    if (fabsf(gain - g_gainCur) < 1e-4f * gain) g_gainCur = gain;

    /* ---- Messung: die unveränderten BlackHole-Samples (vor Taktausgleich, Pegel, Korrektur, Filtern),
     *      nur die BlackHole-Lautstärke herausgerechnet ---- */
    for (UInt32 i = 0; i < g_measN; i++) {
        g_measL[i] *= compL; g_measR[i] *= compR;
        if (fabsf(g_measL[i]) > inPeak) inPeak = fabsf(g_measL[i]);
        if (fabsf(g_measR[i]) > inPeak) inPeak = fabsf(g_measR[i]);
    }
    if (!measure) inPeak = 0.0f;                             /* stumm / gerade geändert: nicht messen */
    {
        float cur = atomic_load_explicit(&g_inPeak, memory_order_relaxed);
        while (inPeak > cur &&
               !atomic_compare_exchange_weak_explicit(&g_inPeak, &cur, inPeak, memory_order_relaxed, memory_order_relaxed)) { }
    }
    if (g_lufs) {
        double sr = atomic_load_explicit(&g_sr, memory_order_relaxed);
        if (sr != g_lufsRate) { lufs_set_rate(g_lufs, sr); g_lufsRate = sr; }
        if (atomic_exchange(&g_lufsResetReq, 0)) lufs_reset(g_lufs);
        if (measure && g_measN) lufs_process(g_lufs, g_measL, g_measR, (int)g_measN);   /* Pausen zählen nicht mit */
        atomic_store_explicit(&g_lufsI, (float)lufs_integrated(g_lufs), memory_order_relaxed);
        atomic_store_explicit(&g_lufsS, (float)lufs_shortterm(g_lufs), memory_order_relaxed);
        atomic_store_explicit(&g_lufsM, (float)lufs_momentary(g_lufs), memory_order_relaxed);
        atomic_store_explicit(&g_lufsSec, (float)lufs_measured_seconds(g_lufs), memory_order_relaxed);
    }
    const int scopeOn = atomic_load_explicit(&g_tapScope.on, memory_order_relaxed);
    const int scopePost = atomic_load_explicit(&g_tapScope.post, memory_order_relaxed);
    const int specOn = atomic_load_explicit(&g_tapSpec.on, memory_order_relaxed);
    const int specPost = atomic_load_explicit(&g_tapSpec.post, memory_order_relaxed);
    /* PRE: Eingang vor jeder Bearbeitung (nach dem transparenten Taktausgleich) */
    if (scopeOn && !scopePost) scope_tap(g_inL, g_inR, n);
    if (specOn && !specPost) tap_write(&g_tapSpec, g_inL, g_inR, n);

    /* Bypass-Rampe (gilt für Stereo und System; im System überbrückt sie nur die Korrektur) */
    {
        const int byp = atomic_load_explicit(&g_bypass, memory_order_relaxed);
        float target = byp ? 1.0f : 0.0f;
        if (!byp && g_convIdle) { g_convIdle = 0; g_resumeLeft = g_block; }   /* Faltungen erst wieder füllen */
        if (g_resumeLeft > 0) { target = 1.0f; g_resumeLeft -= (int)n; }
        const float step = 1.0f / FADE;
        for (UInt32 i = 0; i < n; i++) { g_bmix = ramp_to(g_bmix, target, step); g_bm[i] = g_bmix; }
        g_convIdle = byp && g_bm[0] >= 1.0f;           /* ganzer Block trocken: Faltungsausgabe wird nicht gebraucht */
    }

    /* Systemwechsel: Blende aus → neues System übernehmen → Blende ein */
    const double srNow = atomic_load_explicit(&g_sr, memory_order_relaxed);
    if (atomic_load_explicit(&g_sysPending, memory_order_acquire) && g_master <= 0.0f) {
        SysConfig *nc = atomic_exchange(&g_sysPending, NULL);
        if (nc) {
            retire_sys(g_sys);
            g_sys = nc;
            for (int k = 0; k < nc->count; k++) spk_reset(nc, k, srNow);
        }
    }
    {
        const float target = atomic_load_explicit(&g_sysPending, memory_order_relaxed) ? 0.0f : 1.0f;
        for (UInt32 i = 0; i < n; i++) { g_master = ramp_to(g_master, target, 1.0f / SYS_FADE); g_mf[i] = g_master; }
    }

    /* Ausgangskanäle des Geräts (über alle Puffer gezählt) */
    int nOut = 0;
    for (UInt32 b = 0; b < out->mNumberBuffers; b++) nOut += (int)out->mBuffers[b].mNumberChannels;
    if (nOut > VC_MAX_OUTPUTS) nOut = VC_MAX_OUTPUTS;

    const SysConfig *sys = (g_sys && g_sys->count > 0) ? g_sys : NULL;
    if (sys) {
        /* ---- Systembetrieb ---- */
        /* Korrektur für das ganze System (Faltung oder Equalizer), vor der Weiche; BYPASS: trocken mit gleicher Latenz */
        run_stereo(sys->global, g_xL, g_xR, g_dL, g_dR, g_yL, g_yR, g_bm, (int)n, srNow);
        dsp_process(g_yL, g_yR, (int)n);                      /* Mono, Low/High Cut, Mid Focus für alle */
        if (scopeOn && scopePost) scope_tap(g_yL, g_yR, n);   /* POST = Programm vor der Weiche */
        if (specOn && specPost) tap_write(&g_tapSpec, g_yL, g_yR, n);
        for (int ch = 0; ch < nOut; ch++) memset(g_out[ch], 0, sizeof(float) * n);
        for (int k = 0; k < sys->count; k++) spk_process(sys, k, g_yL, g_yR, n, srNow);
    } else {
        /* ---- Stereo-Betrieb ---- */
        if (!g_old) {
            VCFilter *p = atomic_exchange(&g_pending, NULL);
            if (p) { g_old = g_cur; g_cur = p; g_fadePos = -(p == &g_passthrough ? g_block : p->warmup); }
        }
        /* je Filter inkl. BYPASS (mit dessen Latenz), dann alt → neu überblenden */
        run_stereo(g_cur, g_xL, g_xR, g_dL, g_dR, g_yL, g_yR, g_bm, (int)n, srNow);
        if (g_old) {
            run_stereo(g_old, g_xL, g_xR, g_dL, g_dR, g_oL, g_oR, g_bm, (int)n, srNow);
            for (UInt32 i = 0; i < n; i++) {
                float g = (float)(g_fadePos + (int)i) / FADE;
                if (g < 0.0f) g = 0.0f;
                if (g > 1.0f) g = 1.0f;
                g_yL[i] = g_oL[i] + (g_yL[i] - g_oL[i]) * g;
                g_yR[i] = g_oR[i] + (g_yR[i] - g_oR[i]) * g;
            }
            g_fadePos += (int)n;
            if (g_fadePos >= FADE) { retire(g_old); g_old = NULL; }
        }
        dsp_process(g_yL, g_yR, (int)n);                      /* Klangfilter (auch bei Bypass aktiv) */
        if (scopeOn && scopePost) scope_tap(g_yL, g_yR, n);   /* POST: was die Lautsprecher bekommen */
        if (specOn && specPost) tap_write(&g_tapSpec, g_yL, g_yR, n);
    }

    /* Ausgabe: Kanäle über alle Puffer durchgezählt (nicht verschachtelt, verschachtelt, Aggregat) */
    float peak = 0.0f;
    int base = 0;
    for (UInt32 b = 0; b < out->mNumberBuffers; b++) {
        AudioBuffer *buf = &out->mBuffers[b];
        const UInt32 nc = buf->mNumberChannels;
        float *d = (float *)buf->mData;
        for (UInt32 c = 0; c < nc; c++) {
            const int flat = base + (int)c;
            const float *srcBuf = sys ? (flat < VC_MAX_OUTPUTS ? g_out[flat] : NULL)
                                      : (flat == 0 ? g_yL : flat == 1 ? g_yR : NULL);
            for (UInt32 i = 0; i < n; i++) {
                float v = srcBuf ? srcBuf[i] * g_mf[i] : 0.0f;
                float a = fabsf(v);
                if (a > peak) peak = a;
                d[(offset + i) * nc + c] = v;
            }
        }
        base += (int)nc;
    }
    /* Ausgangs-Spitze (nur für die Übersteuerungswarnung in den Einstellungen).
       CAS-Schleife: kein Peak geht verloren, auch wenn vc_engine_stats() gleichzeitig zurücksetzt. */
    float curPeak = atomic_load_explicit(&g_peak, memory_order_relaxed);
    while (peak > curPeak &&
           !atomic_compare_exchange_weak_explicit(&g_peak, &curPeak, peak, memory_order_relaxed, memory_order_relaxed)) { }
}

static OSStatus output_proc(AudioObjectID dev, const AudioTimeStamp *now,
                            const AudioBufferList *inData, const AudioTimeStamp *inTime,
                            AudioBufferList *outData, const AudioTimeStamp *outTime, void *ctx)
{
    (void)dev; (void)now; (void)inData; (void)inTime; (void)ctx;
    if (!outData || outData->mNumberBuffers == 0) return noErr;
    UInt32 total = abl_frames(outData);
    const int hostValid = outTime && (outTime->mFlags & kAudioTimeStampHostTimeValid);
    const double sr = atomic_load_explicit(&g_sr, memory_order_relaxed) > 0 ? atomic_load_explicit(&g_sr, memory_order_relaxed) : 48000.0;
    for (UInt32 off = 0; off < total; off += MAXF) {
        UInt32 n = total - off < MAXF ? total - off : MAXF;
        const double tOut = hostValid ? (double)outTime->mHostTime + (double)off * g_hostFreq / sr : -1.0;
        process_chunk(outData, off, n, tOut);
    }
    return noErr;
}

static int read_vol(AudioObjectID dev, AudioObjectPropertySelector sel, UInt32 el, void *out, UInt32 size)
{
    AudioObjectPropertyAddress a = { sel, kAudioObjectPropertyScopeOutput, el };
    if (!AudioObjectHasProperty(dev, &a)) return 0;
    UInt32 sz = size;
    return AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, out) == noErr;
}

/* Liest Lautstärke und Stummschaltung des Eingangsgeräts (BlackHole) und setzt die Kompensation. */
static void update_input_volume(void)
{
    AudioObjectID dev = g_inDev;
    float gL = 1.0f, gR = 1.0f, shownDb = 0.0f;
    int has = 0, atMin = 0;
    UInt32 elements[2] = { 1, 2 };

    Float32 db = 0;
    AudioValueRange range = { -96.0, 0.0 };
    if (read_vol(dev, kAudioDevicePropertyVolumeDecibels, kAudioObjectPropertyElementMain, &db, sizeof db)) {
        has = 1;
        read_vol(dev, kAudioDevicePropertyVolumeRangeDecibels, kAudioObjectPropertyElementMain, &range, sizeof range);
        gL = gR = powf(10.0f, db / 20.0f);
        shownDb = db;
        atMin = db <= (float)range.mMinimum + 0.01f;
    } else {                                          /* Geräte ohne Master: je Kanal */
        float *g[2] = { &gL, &gR };
        for (int c = 0; c < 2; c++) {
            Float32 cdb = 0;
            if (read_vol(dev, kAudioDevicePropertyVolumeDecibels, elements[c], &cdb, sizeof cdb)) {
                has = 1;
                read_vol(dev, kAudioDevicePropertyVolumeRangeDecibels, elements[c], &range, sizeof range);
                *g[c] = powf(10.0f, cdb / 20.0f);
                if (cdb <= (float)range.mMinimum + 0.01f) atMin = 1;
                shownDb = c == 0 ? cdb : 0.5f * (shownDb + cdb);
            }
        }
    }

    UInt32 mute = 0, chMute = 0;
    read_vol(dev, kAudioDevicePropertyMute, kAudioObjectPropertyElementMain, &mute, sizeof mute);
    for (int c = 0; c < 2; c++)
        if (read_vol(dev, kAudioDevicePropertyMute, elements[c], &chMute, sizeof chMute) && chMute) mute = 1;

    int paused = mute || atMin || gL < 1e-5f || gR < 1e-5f;
    atomic_store(&g_compL, paused ? 1.0f : 1.0f / gL);
    atomic_store(&g_compR, paused ? 1.0f : 1.0f / gR);
    atomic_store(&g_inVolDb, shownDb);
    atomic_store(&g_inHasVolume, has);
    atomic_store(&g_measurePaused, paused);
    atomic_store(&g_holdReq, 1);
}

static OSStatus volume_listener(AudioObjectID obj, UInt32 n, const AudioObjectPropertyAddress *a, void *c)
{
    (void)obj; (void)n; (void)a; (void)c;
    update_input_volume();
    return noErr;
}

#define MAX_VOL_LISTENERS 9
static AudioObjectPropertyAddress g_volAddr[MAX_VOL_LISTENERS];
static int g_nVolAddr;

static void add_volume_listeners(AudioObjectID dev)
{
    AudioObjectPropertySelector sels[3] = { kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyVolumeDecibels, kAudioDevicePropertyMute };
    UInt32 els[3] = { kAudioObjectPropertyElementMain, 1, 2 };
    g_nVolAddr = 0;
    for (int s = 0; s < 3; s++)
        for (int e = 0; e < 3; e++) {
            AudioObjectPropertyAddress a = { sels[s], kAudioObjectPropertyScopeOutput, els[e] };
            if (AudioObjectHasProperty(dev, &a) && g_nVolAddr < MAX_VOL_LISTENERS &&
                AudioObjectAddPropertyListener(dev, &a, volume_listener, NULL) == noErr)
                g_volAddr[g_nVolAddr++] = a;
        }
}

static void remove_volume_listeners(AudioObjectID dev)
{
    for (int i = 0; i < g_nVolAddr; i++) AudioObjectRemovePropertyListener(dev, &g_volAddr[i], volume_listener, NULL);
    g_nVolAddr = 0;
}

float vc_engine_input_volume_db(void) { return atomic_load(&g_inHasVolume) ? atomic_load(&g_inVolDb) : 0.0f; }
int   vc_engine_input_has_volume(void) { return atomic_load(&g_inHasVolume); }
int   vc_engine_measure_paused(void)  { return atomic_load(&g_measurePaused); }

static OSStatus rate_listener(AudioObjectID obj, UInt32 n, const AudioObjectPropertyAddress *a, void *c)
{
    (void)n; (void)a; (void)c;
    if (obj == g_outDev) atomic_store(&g_sr, vc_device_rate(obj));
    if (g_rateCb) g_rateCb(obj, vc_device_rate(obj), g_rateCtx);
    return noErr;
}

/* ---------- Steuerung ---------- */

static void set_buffer_size(AudioObjectID dev, UInt32 frames)
{
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal);
    AudioObjectSetPropertyData(dev, &a, 0, NULL, sizeof frames, &frames);
}

/* tatsächlicher Puffer des Geräts (manche Geräte, z. B. Bluetooth, lehnen kleine Puffer ab); 0 = unbekannt */
static UInt32 get_buffer_size(AudioObjectID dev)
{
    UInt32 frames = 0, sz = sizeof frames;
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal);
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, &frames) != noErr) return 0;
    return frames;
}

int vc_device_is_bluetooth(uint32_t dev)
{
    UInt32 t = 0, sz = sizeof t;
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal);
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, &t) != noErr) return 0;
    return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE;
}

static int cmp_double(const void *a, const void *b)
{
    const double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

int vc_device_rates(uint32_t dev, double *rates, int max)
{
    static const double standard[] = { 32000, 44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000 };
    int n = 0;
    if (!rates || max < 1) return 0;
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyAvailableNominalSampleRates, kAudioObjectPropertyScopeGlobal);
    UInt32 sz = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &sz) == noErr && sz >= sizeof(AudioValueRange)) {
        AudioValueRange *r = malloc(sz);
        if (r && AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, r) == noErr) {
            const int count = (int)(sz / sizeof(AudioValueRange));
            for (int k = 0; k < count; k++) {
                for (int j = 0; j < (int)(sizeof standard / sizeof standard[0]); j++) {
                    const double f = standard[j];
                    if (f < r[k].mMinimum - 0.5 || f > r[k].mMaximum + 0.5) continue;
                    int dup = 0;
                    for (int i = 0; i < n; i++) if (fabs(rates[i] - f) < 0.5) dup = 1;
                    if (!dup && n < max) rates[n++] = f;
                }
                /* einzelne, unübliche Rate (z. B. 24 kHz) trotzdem anbieten */
                if (fabs(r[k].mMaximum - r[k].mMinimum) < 0.5 && r[k].mMinimum > 0) {
                    int dup = 0;
                    for (int i = 0; i < n; i++) if (fabs(rates[i] - r[k].mMinimum) < 0.5) dup = 1;
                    if (!dup && n < max) rates[n++] = r[k].mMinimum;
                }
            }
        }
        free(r);
    }
    if (n == 0) { const double cur = vc_device_rate(dev); if (cur > 0) rates[n++] = cur; }
    qsort(rates, (size_t)n, sizeof(double), cmp_double);
    return n;
}

int vc_engine_hw_frames(void) { return g_running ? (int)g_hwFrames : 0; }

int vc_engine_start(uint32_t inDev, uint32_t outDev, int blockSize, char *err, int errLen)
{
    vc_engine_stop();
    if (inDev == outDev) { seterr(err, errLen, "Input and output device are identical."); return -1; }
    if (blockSize < 64 || blockSize > 8192 || (blockSize & (blockSize - 1))) {
        seterr(err, errLen, "Invalid block size."); return -1;
    }
    /* Gerätepuffer = blockSize (höchstens 512). Die Faltung rechnet mit mindestens 256er-Blöcken – kleinere
     * Blöcke würden lange Filter vervielfachen; der Equalizer hat ohnehin keine Blocklatenz. */
    g_block = blockSize < 256 ? 256 : blockSize;
    UInt32 hw = (UInt32)(blockSize < 512 ? blockSize : 512);
    /* Bluetooth: mindestens 512. Die Verbindung selbst hat 150 … 250 ms Latenz und liefert unregelmäßiger –
     * kleinere Puffer bringen dort nichts außer Aussetzern. */
    const int bt = vc_device_is_bluetooth(outDev);
    if (bt && hw < 512) hw = 512;
    set_buffer_size(inDev, hw);
    set_buffer_size(outDev, hw);
    /* Was die Geräte tatsächlich nehmen: Lehnt eines den kleinen Puffer ab, gilt dessen Größe für den Ring –
     * sonst wäre der Sicherheitsabstand kürzer als ein Callback (Dauer-Aussetzer). */
    {   const UInt32 aIn = get_buffer_size(inDev), aOut = get_buffer_size(outDev);
        if (aIn > hw && aIn <= MAXF) hw = aIn;
        if (aOut > hw && aOut <= MAXF) hw = aOut; }
    /* Ring: 3 Puffer, bei Ultra Low (≤ 128) 2 Puffer, Bluetooth 4; wächst bei Aussetzern um je einen Puffer */
    g_hwFrames = hw;
    g_target = (bt ? hw * 4 : hw <= 128 ? hw * 2 : hw * 3) + RING_MARGIN;
    g_targetMax = hw * 16 + RING_MARGIN;
    if (g_targetMax < 2048) g_targetMax = 2048;
    if (g_targetMax > RING_FRAMES / 5) g_targetMax = RING_FRAMES / 5;   /* „zu voll“ (4 × Ziel) bleibt im Ring */
    if (g_target > g_targetMax) g_target = g_targetMax;
    atomic_store(&g_targetShown, g_target);

    atomic_store(&g_wr, 0); atomic_store(&g_rd, 0);
    atomic_store(&g_resetReq, 0); atomic_store(&g_dropouts, 0);
    rs_build();
    g_hostFreq = host_ticks_per_second();
    g_rsOn = atomic_load(&g_clockSync); g_rdInt = 0; g_mu = 0.0; g_ratio = 1.0; g_piI = 0.0; rs_unlock();
    atomic_store(&g_ppmShown, 0.0f); atomic_store(&g_inSnapSeq, 0);
    g_primed = 0; g_cur = &g_passthrough; g_old = NULL; g_fadePos = 0;
    g_bmix = atomic_load(&g_bypass) ? 1.0f : 0.0f;
    g_convIdle = 0; g_resumeLeft = 0;
    memset(g_dlyL, 0, sizeof g_dlyL); memset(g_dlyR, 0, sizeof g_dlyR);
    { double sr = vc_device_rate(outDev); atomic_store(&g_sr, sr > 0 ? sr : 48000.0); }
    dsp_reset();
    g_gainCur = atomic_load(&g_gain);
    g_master = 0.0f;                                   /* weich einblenden */
    if (g_sys) for (int k = 0; k < g_sys->count; k++) spk_reset(g_sys, k, atomic_load(&g_sr));
    if (!g_lufs) { g_lufs = lufs_create(atomic_load(&g_sr)); g_lufsRate = atomic_load(&g_sr); }

    g_inDev = inDev; g_outDev = outDev;
    if (AudioDeviceCreateIOProcID(inDev, input_proc, NULL, &g_inProc) != noErr) {
        seterr(err, errLen, "Could not open the input (virtual device)."); return -1;
    }
    if (AudioDeviceCreateIOProcID(outDev, output_proc, NULL, &g_outProc) != noErr) {
        AudioDeviceDestroyIOProcID(inDev, g_inProc);
        seterr(err, errLen, "Could not open the output device."); return -1;
    }
    AudioObjectPropertyAddress ra = addr(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    AudioObjectAddPropertyListener(inDev, &ra, rate_listener, NULL);
    AudioObjectAddPropertyListener(outDev, &ra, rate_listener, NULL);
    add_volume_listeners(inDev);
    update_input_volume();
    g_holdLeft = 0; atomic_store(&g_holdReq, 0);

    if (AudioDeviceStart(outDev, g_outProc) != noErr || AudioDeviceStart(inDev, g_inProc) != noErr) {
        g_running = 1; vc_engine_stop();
        seterr(err, errLen, "Audio could not be started. Allow microphone access for Velar Core "
                            "(System Settings > Privacy & Security > Microphone).");
        return -1;
    }
    g_running = 1;
    return 0;
}

void vc_engine_stop(void)
{
    if (!g_running) return;
    AudioObjectPropertyAddress ra = addr(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    AudioObjectRemovePropertyListener(g_inDev, &ra, rate_listener, NULL);
    AudioObjectRemovePropertyListener(g_outDev, &ra, rate_listener, NULL);
    remove_volume_listeners(g_inDev);
    AudioDeviceStop(g_inDev, g_inProc);
    AudioDeviceStop(g_outDev, g_outProc);
    AudioDeviceDestroyIOProcID(g_inDev, g_inProc);
    AudioDeviceDestroyIOProcID(g_outDev, g_outProc);
    g_running = 0;
    /* Audio-Threads laufen nicht mehr: alles freigeben */
    vc_filter_destroy(atomic_exchange(&g_pending, NULL));
    vc_filter_destroy(g_cur); vc_filter_destroy(g_old);
    g_cur = &g_passthrough; g_old = NULL;
    g_stereoLatest = NULL;
    vc_engine_poll();
}

int vc_engine_running(void) { return g_running; }
int vc_engine_ring_frames(void) { return g_running ? (int)atomic_load(&g_targetShown) : 0; }
int vc_engine_conv_block(void) { return g_block; }

int vc_engine_install_filter(VCFilter *f)
{
    if (f && (f->mono || (!f->eq && f->block != g_block))) {
        vc_filter_destroy(f);      /* das laufende Filter bleibt unverändert */
        return -1;
    }
    VCFilter *prev = atomic_exchange(&g_pending, f ? f : &g_passthrough);
    vc_filter_destroy(prev);       /* wurde nie vom Audio-Thread übernommen */
    g_stereoLatest = f;
    return 0;
}

void vc_engine_set_bypass(int on)       { atomic_store(&g_bypass, on ? 1 : 0); }
void vc_engine_set_gain_db(float db)    { atomic_store(&g_gain, powf(10.0f, db / 20.0f)); }
void vc_engine_reset_buffers(void)      { atomic_store(&g_resetReq, 1); }

void vc_engine_poll(void)
{
    for (int i = 0; i < RQ; i++) {
        VCFilter *f = atomic_exchange(&g_retired[i], NULL);
        if (f) vc_filter_destroy(f);
        sys_free(atomic_exchange(&g_sysRetired[i], NULL));
    }
}

/* ---------- Lautsprechersystem: Steuerung ---------- */

static void store_speaker(SysConfig *c, int k, const VCSpeaker *s)
{
    int hp = s->hpType, lp = s->lpType;
    atomic_store(&c->hpType[k], hp >= VC_XO_OFF && hp <= VC_XO_LR48 ? hp : VC_XO_OFF);
    atomic_store(&c->lpType[k], lp >= VC_XO_OFF && lp <= VC_XO_LR48 ? lp : VC_XO_OFF);
    atomic_store(&c->hpHz[k], s->hpHz < 5.0f ? 5.0f : s->hpHz > 100000.0f ? 100000.0f : s->hpHz);
    atomic_store(&c->lpHz[k], s->lpHz < 5.0f ? 5.0f : s->lpHz > 100000.0f ? 100000.0f : s->lpHz);
    float db = s->gainDb < -80.0f ? -80.0f : s->gainDb > 24.0f ? 24.0f : s->gainDb;
    atomic_store(&c->gainLin[k], powf(10.0f, db / 20.0f));
    atomic_store(&c->delayMs[k], s->delayMs < 0.0f ? 0.0f : s->delayMs > 100.0f ? 100.0f : s->delayMs);
    atomic_store(&c->invert[k], s->invert ? 1 : 0);
    atomic_store(&c->mute[k], s->mute ? 1 : 0);
}

int vc_engine_set_system(const VCSpeaker *speakers, VCFilter *const *filters, int count, VCFilter *global)
{
    if (count < 0 || !speakers) count = 0;
    SysConfig *c = calloc(1, sizeof *c);
    if (!c) {
        for (int k = 0; filters && k < count; k++) vc_filter_destroy(filters[k]);
        vc_filter_destroy(global);
        return -1;
    }
    /* nur Stereo-Filter (Faltung mit L/R oder Stereo-EQ) */
    if (global && (global->mono || (!global->eq && (!global->L || !global->R)))) { vc_filter_destroy(global); global = NULL; }
    c->global = global;
    for (int k = 0; k < count; k++) {
        VCFilter *f = filters ? filters[k] : NULL;
        if (k >= VC_MAX_SPEAKERS) { vc_filter_destroy(f); continue; }
        if (f && (!f->mono || (!f->eq && !f->L))) { vc_filter_destroy(f); f = NULL; }   /* nur Mono-Filter */
        c->filter[k] = f;
        if (f && !f->eq) c->anyConv = 1;
        c->outCh[k] = speakers[k].outChannel;
        c->src[k] = speakers[k].source >= 0 && speakers[k].source <= 2 ? speakers[k].source : 2;
        store_speaker(c, k, &speakers[k]);
    }
    c->count = count > VC_MAX_SPEAKERS ? VC_MAX_SPEAKERS : count;
    SysConfig *old = atomic_exchange(&g_sysPending, c);    /* nie übernommen: direkt freigeben */
    sys_free(old);
    g_sysLatest = c;
    return 0;
}

int vc_engine_update_speaker(int index, const VCSpeaker *speaker)
{
    SysConfig *c = g_sysLatest;
    if (!c || !speaker || index < 0 || index >= c->count) return -1;
    store_speaker(c, index, speaker);
    return 0;
}

int vc_engine_system_count(void) { return g_sysLatest ? g_sysLatest->count : 0; }

/* Steuerthread (gleiche Queue wie install/set_system/poll/stop): das zuletzt übergebene Filter
 * wird erst freigegeben, nachdem ein neueres übergeben wurde – der Zeiger ist hier also gültig. */
int vc_engine_update_eq(int slot, const VCEqBand *bandsL, int countL, const VCEqBand *bandsR, int countR, float preampDb)
{
    VCFilter *f = NULL;
    SysConfig *c = g_sysLatest;
    if (c && c->count > 0) {
        if (slot < 0) f = c->global;
        else if (slot < c->count) f = c->filter[slot];
    } else if (slot < 0) {
        f = g_stereoLatest;
    }
    if (!f || f == &g_passthrough || !f->eq) return -1;
    eq_set(f->eq, 0, bandsL, countL);
    eq_set_preamp(f->eq, 0, preampDb);
    if (f->eq->channels == 2) {
        eq_set(f->eq, 1, bandsR, countR);
        eq_set_preamp(f->eq, 1, preampDb);
    }
    return 0;
}

void vc_engine_stats(int *dropouts, float *peakDb)
{
    if (dropouts) *dropouts = atomic_load(&g_dropouts);
    float p = atomic_exchange(&g_peak, 0.0f);
    if (peakDb) *peakDb = p > 1e-9f ? 20.0f * log10f(p) : -180.0f;
}

void vc_engine_set_rate_callback(VCRateCallback cb, void *ctx) { g_rateCtx = ctx; g_rateCb = cb; }

void  vc_loudness_reset(void)       { atomic_store(&g_lufsResetReq, 1); }
float vc_loudness_integrated(void)  { return atomic_load(&g_lufsI); }
float vc_loudness_shortterm(void)   { return atomic_load(&g_lufsS); }
float vc_loudness_momentary(void)   { return atomic_load(&g_lufsM); }
float vc_loudness_seconds(void)     { return atomic_load(&g_lufsSec); }

void vc_engine_input_stats(float *peakDb)
{
    float p = atomic_exchange(&g_inPeak, 0.0f);
    if (peakDb) *peakDb = p > 1e-9f ? 20.0f * log10f(p) : -180.0f;
}

/* ---------- Goniometer ---------- */

void vc_scope_enable(int on)
{
    if (on) {
        tap_flush(&g_tapScope);
        atomic_store(&g_scopeResetReq, 1);
    } else {
        atomic_store(&g_corrValid, 0);
    }
    atomic_store(&g_tapScope.on, on ? 1 : 0);
}

void vc_scope_set_source(int post)
{
    atomic_store(&g_tapScope.post, post ? 1 : 0);
    atomic_store(&g_scopeResetReq, 1);
    tap_flush(&g_tapScope);
}

int vc_scope_read(float *interleavedLR, int maxFrames) { return tap_read(&g_tapScope, interleavedLR, maxFrames); }

float vc_scope_correlation(int *valid)
{
    int v = g_running && atomic_load(&g_tapScope.on) && atomic_load(&g_corrValid);
    if (valid) *valid = v;
    return v ? atomic_load(&g_corr) : 0.0f;
}

/* ---------- Spektrumanalysator: Abgriff ---------- */

void vc_spectrum_tap_enable(int on)
{
    if (on) tap_flush(&g_tapSpec);
    atomic_store(&g_tapSpec.on, on ? 1 : 0);
}

void vc_spectrum_tap_source(int post)
{
    atomic_store(&g_tapSpec.post, post ? 1 : 0);
    tap_flush(&g_tapSpec);
}

int vc_spectrum_tap_read(float *interleavedLR, int maxFrames) { return tap_read(&g_tapSpec, interleavedLR, maxFrames); }

double vc_engine_sample_rate(void) { return atomic_load(&g_sr); }
