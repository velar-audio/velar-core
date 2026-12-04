// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/*
 * vcengine.h – öffentliche C-Schnittstelle der Raumkorrektur-Engine (für Swift)
 */
#ifndef VCENGINE_H
#define VCENGINE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---------- Geräte ---------- */
int         vc_device_count(void);              /* aktualisiert die Geräteliste */
uint32_t    vc_device_id(int index);
const char *vc_device_name(int index);
const char *vc_device_uid(int index);
int         vc_device_inputs(int index);
int         vc_device_outputs(int index);
double      vc_device_rate(uint32_t device);
int         vc_device_set_rate(uint32_t device, double rate);  /* 0 = ok */
uint32_t    vc_default_output(void);
/* Benachrichtigung, wenn Geräte hinzukommen oder verschwinden (CoreAudio-Thread!) */
typedef void (*VCDevicesCallback)(void *ctx);
void        vc_set_devices_callback(VCDevicesCallback cb, void *ctx);
int         vc_set_default_output(uint32_t device);

/* ---------- WAV ---------- */
typedef struct { int channels; int frames; int sampleRate; } VCWavInfo;
int vc_wav_info(const char *path, VCWavInfo *out);             /* 0 = ok, liest nur den Header */

/* ---------- Filter ---------- */
typedef struct VCFilter VCFilter;
/* Lädt L/R-Impulsantwort (Kanal chL/chR der jeweiligen Datei) und rechnet
 * sie bei Bedarf auf targetRate um. */
VCFilter *vc_filter_create(const char *pathL, int chL, const char *pathR, int chR,
                           int targetRate, int blockSize, char *err, int errLen);
void      vc_filter_destroy(VCFilter *f);

/* ---------- Parametrischer Equalizer (Alternative zur Faltung) ----------
 * Keine Latenz, unabhängig von der Sample-Rate (wird mit der Rate der Engine ausgelegt).
 * Das Ergebnis ist ein VCFilter wie eine Faltung: vc_engine_install_filter (Stereo) bzw.
 * vc_engine_set_system (mono = 1 für einen Lautsprecher, mono = 0 für das ganze System). */
enum { VC_EQ_PEAK = 0, VC_EQ_LOWSHELF, VC_EQ_HIGHSHELF, VC_EQ_HIGHPASS, VC_EQ_LOWPASS, VC_EQ_NOTCH };
#define VC_EQ_MAX_BANDS 24
typedef struct {
    int   type;            /* VC_EQ_* */
    float freqHz;          /* Mitten- bzw. Eckfrequenz */
    float gainDb;          /* Glocke / Kuhschwanz; bei Hoch-/Tiefpass und Kerbe ohne Bedeutung */
    float q;               /* Güte (Hoch-/Tiefpass 0,707 = Butterworth 12 dB/Okt; Kuhschwanz 0,707 = ohne Überschwingen) */
    int   enabled;
} VCEqBand;
/* mono = 1: nur bandsL (ein Lautsprecher im System); sonst L und R. preampDb: Vorverstärkung (Headroom) */
VCFilter *vc_filter_create_eq(const VCEqBand *bandsL, int countL, const VCEqBand *bandsR, int countR,
                              float preampDb, int mono);
/* Frequenzgang eines Bandes (gleiche Auslegung wie im Audio), für die Anzeige */
void vc_eq_response(const VCEqBand *band, double sampleRate, double freq, double *re, double *im);

/* ---------- Engine ---------- */
int  vc_engine_start(uint32_t inDevice, uint32_t outDevice, int blockSize, char *err, int errLen);
void vc_engine_stop(void);
int  vc_engine_running(void);
/* Puffer zwischen BlackHole und Ausgabe (Samples; wächst nach Aussetzern). 0 = Engine aus */
int  vc_engine_ring_frames(void);
/* tatsächlicher Gerätepuffer je Callback (Samples), 0 = Engine läuft nicht */
int  vc_engine_hw_frames(void);
/* Bluetooth-Gerät? (Kopfhörer, Lautsprecher – auch Bluetooth LE) */
int  vc_device_is_bluetooth(uint32_t dev);
/* Sample-Raten, die das Gerät kann (aufsteigend, Bereiche als Standardraten 32 … 384 kHz). Rückgabe: Anzahl */
int  vc_device_rates(uint32_t dev, double *rates, int max);
/* Blockgröße der Faltung: blockSize, aber mindestens 256 (Filter müssen damit erzeugt werden) */
int  vc_engine_conv_block(void);
/* Übernimmt den Besitz von f. NULL = ohne Filter (durchschleifen). Wechsel mit Überblendung.
 * Latenz: eine Faltung verzögert um eine Blocklänge, Equalizer und „ohne Filter“ nicht. */
int  vc_engine_install_filter(VCFilter *f);
void vc_engine_set_bypass(int on);                              /* weich überblendet */
/* Taktausgleich zwischen BlackHole (Rechnertakt) und Ausgabegerät (eigener Quarz), Standard: an.
 * Ohne ihn entsteht alle 10 … 60 Minuten eine kurze Lücke, sobald der Puffer leer- oder vollläuft. */
void  vc_engine_set_clock_sync(int on);
/* Gemessene Taktabweichung in ppm (+ = BlackHole schneller als das Ausgabegerät); locked = 1 sobald eingeregelt */
float vc_engine_clock_ppm(int *locked);
void vc_engine_set_gain_db(float db);
void vc_engine_reset_buffers(void);
void vc_engine_poll(void);                                      /* gibt alte Filter frei */
void vc_engine_stats(int *dropouts, float *peakDb);             /* Ausgangs-Spitze (alle Kanäle) seit letztem Aufruf */
/* Sample-Peak des unbearbeiteten Eingangs (vor Pegel, Faltung, Filtern) seit letztem Aufruf */
void vc_engine_input_stats(float *peakDb);
/* Lautstärke, die BlackHole anwendet – wird für dBFS/LUFS herausgerechnet (Messung = wie bei 100 %) */
float vc_engine_input_volume_db(void);
int   vc_engine_input_has_volume(void);
int   vc_engine_measure_paused(void);       /* 1 = BlackHole stumm oder 0 %: Messung pausiert */

/* ---------- Klangfilter (nach der Faltung, auch im Bypass aktiv) ---------- */
void vc_engine_set_lowcut(int on, float hz);        /* Hochpass */
void vc_engine_set_highcut(int on, float hz);       /* Tiefpass */
void vc_engine_set_mono(int on);                    /* Mono-Summierung (L+R)/2 */
/* 0 = Dual Mono (beide Lautsprecher), 1 = True Mono links, 2 = True Mono rechts */
void vc_engine_set_mono_mode(int mode);
void vc_engine_set_midfocus(int on);                /* Bandpass 200 Hz – 2 kHz */
/* 0 = 6 dB/Oktave, 1 = 12 dB/Oktave */
void vc_engine_set_slopes(int cutSlope12dB, int midSlope12dB);

/* ---------- Lautheit (ITU-R BS.1770-4 / EBU R128) am unbearbeiteten Eingang ---------- */
void  vc_loudness_reset(void);
float vc_loudness_integrated(void);     /* LUFS, -INFINITY solange kein Block das Gate passiert */
float vc_loudness_shortterm(void);
float vc_loudness_momentary(void);
float vc_loudness_seconds(void);        /* Messdauer seit Reset */

/* ---------- Lautsprechersystem: mehrere Lautsprecher mit Frequenzweiche ---------- */
/* Weichentypen (Hoch- und Tiefpass) */
enum { VC_XO_OFF = 0, VC_XO_BW6, VC_XO_BW12, VC_XO_LR12, VC_XO_BW18, VC_XO_BW24, VC_XO_LR24, VC_XO_LR48 };
#define VC_MAX_SPEAKERS 16
#define VC_MAX_OUTPUTS  64
typedef struct {
    int   outChannel;      /* 0-basiert: Kanal des Ausgabegeräts (bei mehreren Geräten: des Aggregats) */
    int   source;          /* 0 = L, 1 = R, 2 = L+R (Mono, z. B. Subwoofer) */
    int   hpType;          /* Hochpass VC_XO_* */
    float hpHz;
    int   lpType;          /* Tiefpass VC_XO_* */
    float lpHz;
    float gainDb;
    float delayMs;         /* Laufzeitausgleich 0 … 100 ms */
    int   invert;          /* Polarität umkehren */
    int   mute;
} VCSpeaker;
/* Mono-Filter (ein Kanal einer WAV-Datei) für die Faltung eines Lautsprechers (Equalizer: vc_filter_create_eq mit mono = 1) */
VCFilter *vc_filter_create_mono(const char *path, int channel, int targetRate, int blockSize, char *err, int errLen);
/* wie oben, mit fester Verstärkung (dB) – für den Lautheitsangleich im System (vc_filter_match_db) */
VCFilter *vc_filter_create_mono_gain(const char *path, int channel, int targetRate, int blockSize, float gainDb,
                                     char *err, int errLen);
/* Lautheitsangleich: Faltungsfilter senken meist Raummoden ab und sind auf 0 dB Spitze normiert, mit Korrektur
 * klingt es dann leiser als ohne. Mit levelMatch = 1 wird das Filter so verstärkt bzw. abgesenkt, dass es für Musik
 * (rosa Spektrum, K-bewertet wie LUFS, 20 Hz … 20 kHz) genauso laut ist wie ohne Korrektur (BYPASS). Beide Seiten
 * bekommen dieselbe Verstärkung (Balance bleibt), Grenzen −12 … +18 dB.
 * weights: Weichen der Lautsprecher, die das Filter wiedergeben (nur deren gemeinsamer Durchlassbereich zählt),
 * NULL/0 = ganzer Bereich. appliedDb (darf NULL sein): angewandte Verstärkung. */
VCFilter *vc_filter_create_matched(const char *pathL, int chL, const char *pathR, int chR,
                                   int targetRate, int blockSize, int levelMatch,
                                   const VCSpeaker *weights, int nWeights, float *appliedDb,
                                   char *err, int errLen);
/* Nur die Verstärkung für den Lautheitsangleich (dB) berechnen; pathR darf NULL sein. 0 bei Fehler. */
float vc_filter_match_db(const char *pathL, int chL, const char *pathR, int chR, int targetRate,
                         const VCSpeaker *weights, int nWeights, char *err, int errLen);
/* Setzt das System (mit kurzer Ab-/Aufblende). Übernimmt den Besitz der Filter (Eintrag NULL = ohne Faltung).
 * global: Stereo-Korrektur (vc_filter_create oder Stereo-EQ) für das ganze System, vor Mono/Filtern/Weiche; NULL = keine.
 * Ohne Faltung (keine oder nur Equalizer) entsteht keine zusätzliche Latenz.
 * count 0 = Stereo-Betrieb wie bisher. Die Weiche ist ab dem ersten Sample aktiv – auch bei BYPASS. */
int  vc_engine_set_system(const VCSpeaker *speakers, VCFilter *const *filters, int count, VCFilter *global);
/* Ändert Pegel, Laufzeit, Weiche, Polarität und Mute live (Kanal und Quelle nur über set_system) */
int  vc_engine_update_speaker(int index, const VCSpeaker *speaker);
int  vc_engine_system_count(void);             /* 0 = Stereo-Betrieb */
/* Ändert einen laufenden Equalizer live (gleitend, ohne Knacken, ohne Neuaufbau).
 * slot -1 = Stereo-Filter bzw. Korrektur des ganzen Systems, 0 … = Lautsprecher (Index wie in set_system).
 * Rückgabe -1: dort läuft kein Equalizer – dann neu installieren. Gleicher Thread wie install/set_system. */
int  vc_engine_update_eq(int slot, const VCEqBand *bandsL, int countL, const VCEqBand *bandsR, int countR, float preampDb);
/* Komplexer Frequenzgang eines Weichenfilters bei freq (für die Anzeige, gleiche Auslegung wie im Audio) */
void vc_crossover_response(int type, int highpass, double hz, double sampleRate, double freq, double *re, double *im);
/* Mehrere Ausgabegeräte: privates Aggregat (erstes Gerät = Takt, übrige mit Drift-Ausgleich).
 * Kanäle liegen in der Reihenfolge der Geräte hintereinander. Rückgabe: Geräte-ID, 0 = Fehler */
uint32_t vc_aggregate_create(const char *const *uids, int count, char *err, int errLen);
void     vc_aggregate_destroy(void);
uint32_t vc_aggregate_device(void);

/* ---------- Goniometer / Korrelationsgrad ---------- */
void  vc_scope_enable(int on);              /* Abgriff nur, solange das Fenster offen ist */
/* 0 = PRE: unbearbeiteter Eingang wie dBFS/LUFS (BlackHole-Lautstärke herausgerechnet)
 * 1 = POST: nach Raumkorrektur, Mono und Filtern (was die Lautsprecher bekommen) */
void  vc_scope_set_source(int post);
int   vc_scope_read(float *interleavedLR, int maxFrames);   /* neueste Samples seit letztem Aufruf */
float vc_scope_correlation(int *valid);     /* -1 … +1, integriert 0,3 s; valid = 0 bei Stille */

/* ---------- Spektrumanalysator ---------- */
/* Abgriff wie beim Goniometer (eigener Ring): 0 = PRE, 1 = POST */
void   vc_spectrum_tap_enable(int on);
void   vc_spectrum_tap_source(int post);
int    vc_spectrum_tap_read(float *interleavedLR, int maxFrames);
double vc_engine_sample_rate(void);         /* Rate der Verarbeitung (= Ausgabegerät) */

/* Analyse (UI-Thread). Pegel in dBFS, kalibriert auf Sinus: Spitze 0,5 → −6,02 dBFS */
typedef struct {
    int    fftSize;        /* 1024 … 32768, Zweierpotenz */
    int    channel;        /* 0 = L+R (Mitte), 1 = L, 2 = R, 3 = Seite (L−R)/2 */
    int    speed;          /* 0 = schnell, 1 = mittel, 2 = langsam, 3 = Langzeitmittel seit Reset */
    int    smoothing;      /* 0 = aus, 1 = 1/12, 2 = 1/6, 3 = 1/3 Oktave */
    float  tiltDbPerOct;   /* Neigung um 1 kHz, z. B. 3 oder 4,5 für Musik */
    double sampleRate;
} VCSpectrumConfig;
typedef struct VCSpectrum VCSpectrum;
VCSpectrum *vc_spectrum_create(void);
void vc_spectrum_destroy(VCSpectrum *s);
int  vc_spectrum_configure(VCSpectrum *s, const VCSpectrumConfig *cfg);   /* 1 = Analyse neu gestartet */
void vc_spectrum_push(VCSpectrum *s, const float *interleavedLR, int frames);
/* Kurve auf `points` logarithmisch verteilten Frequenzen fMin…fMax (dB); outPeakDb darf NULL sein.
 * Rückgabe 1 = neue Daten eingerechnet */
int  vc_spectrum_curve(VCSpectrum *s, float fMin, float fMax, int points, float *outDb, float *outPeakDb);
void vc_spectrum_reset(VCSpectrum *s, int peakOnly);   /* Mittelung (und Peak-Hold) neu starten */
/* Capture: der angezeigte Verlauf wird ab start() energiegleich über die Zeit gemittelt,
 * stop() hält den Umriss, clear() löscht ihn. Pausen ohne Daten zählen nicht mit. */
void vc_spectrum_capture_start(VCSpectrum *s);
void vc_spectrum_capture_stop(VCSpectrum *s);
void vc_spectrum_capture_clear(VCSpectrum *s);
int  vc_spectrum_capturing(const VCSpectrum *s);
/* 1 = Umriss vorhanden (outDb gefüllt); seconds = aufgenommene Zeit */
int  vc_spectrum_capture_curve(const VCSpectrum *s, int points, float *outDb, double *seconds);

/* ---------- MIDI-Eingang (CoreMIDI) ---------- */
typedef void (*VCMidiCallback)(uint8_t status, uint8_t data1, uint8_t data2, void *ctx);
typedef void (*VCMidiSetupCallback)(void *ctx);       /* Geräte hinzugefügt/entfernt */
int         vc_midi_init(VCMidiCallback cb, VCMidiSetupCallback setupCb, void *ctx);  /* 0 = ok */
int         vc_midi_source_count(void);              /* aktualisiert die Liste */
const char *vc_midi_source_name(int index);
int32_t     vc_midi_source_uid(int index);
int         vc_midi_connect(int32_t uid);             /* 0 = alle Quellen; Rückgabe: Anzahl */
/* Virtueller Eingang „Velar Core In“ (andere Apps senden direkt dorthin) */
void        vc_midi_set_virtual_input(int enabled);

/* Rückmeldung an Controller */
int         vc_midi_dest_count(void);                /* aktualisiert die Liste der Ziele */
const char *vc_midi_dest_name(int index);
int32_t     vc_midi_dest_uid(int index);
/* mode: 0 = aus, 1 = virtueller Port „Velar Core Out“, 2 = Ziel mit uid. Rückgabe 1 = verfügbar */
int         vc_midi_set_feedback(int mode, int32_t uid);
int         vc_midi_send(uint8_t status, uint8_t data1, uint8_t data2);   /* 0 = gesendet */

typedef void (*VCRateCallback)(uint32_t device, double newRate, void *ctx);
void vc_engine_set_rate_callback(VCRateCallback cb, void *ctx);

#ifdef __cplusplus
}
#endif
#endif
