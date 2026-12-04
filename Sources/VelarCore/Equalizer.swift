// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import Foundation
import CEngine

// MARK: - Model

/// How a Room / Speaker entry corrects: convolution with its WAV files or a parametric equalizer.
enum CorrectionType: String, Codable, CaseIterable, Identifiable {
    case convolution, equalizer
    var id: String { rawValue }
    var title: String { self == .convolution ? "Convolution (WAV filters)" : "Equalizer (parametric)" }
    var short: String { self == .convolution ? "FIR" : "EQ" }
}

/// Band types – same order as VC_EQ_* in the engine.
enum EQBandType: Int, Codable, CaseIterable, Identifiable {
    case peak = 0, lowShelf, highShelf, highPass, lowPass, notch
    var id: Int { rawValue }
    var title: String { ["Bell", "Low Shelf", "High Shelf", "High-Pass 12 dB", "Low-Pass 12 dB", "Notch"][rawValue] }
    var short: String { ["PK", "LS", "HS", "HP", "LP", "NO"][rawValue] }
    /// Bell and shelves have a gain; pass filters and the notch do not
    var hasGain: Bool { self == .peak || self == .lowShelf || self == .highShelf }
    var defaultQ: Double { self == .peak ? 1.41 : self == .notch ? 5 : 0.707 }
}

struct EQBand: Codable, Identifiable, Equatable {
    var id = UUID()
    var type: EQBandType = .peak
    var freqHz: Double = 1000
    var gainDb: Double = 0
    var q: Double = 1.41
    var enabled = true

    static let freqRange: ClosedRange<Double> = 10...20000
    static let gainRange: ClosedRange<Double> = -24...18
    static let qRange: ClosedRange<Double> = 0.1...30

    enum CodingKeys: String, CodingKey { case id, type, freqHz, gainDb, q, enabled }

    var engine: VCEqBand {
        VCEqBand(type: Int32(type.rawValue), freqHz: Float(freqHz), gainDb: Float(type.hasGain ? gainDb : 0),
                 q: Float(q), enabled: enabled ? 1 : 0)
    }

    /// Keeps every value inside the ranges the editor offers
    func clamped() -> EQBand {
        var b = self
        b.freqHz = min(max(freqHz.isFinite ? freqHz : 1000, EQBand.freqRange.lowerBound), EQBand.freqRange.upperBound)
        b.gainDb = min(max(gainDb.isFinite ? gainDb : 0, EQBand.gainRange.lowerBound), EQBand.gainRange.upperBound)
        b.q = min(max(q.isFinite ? q : type.defaultQ, EQBand.qRange.lowerBound), EQBand.qRange.upperBound)
        return b
    }
}

extension EQBand {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        type = try c.decodeIfPresent(EQBandType.self, forKey: .type) ?? .peak
        freqHz = try c.decodeIfPresent(Double.self, forKey: .freqHz) ?? 1000
        gainDb = try c.decodeIfPresent(Double.self, forKey: .gainDb) ?? 0
        q = try c.decodeIfPresent(Double.self, forKey: .q) ?? type.defaultQ
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

struct EQSettings: Codable, Equatable {
    /// true: one set of bands for both channels (left is used for both)
    var linked = true
    var left: [EQBand] = []
    var right: [EQBand] = []
    var preampDb: Double = 0

    static let maxBands = Int(VC_EQ_MAX_BANDS)
    static let preampRange: ClosedRange<Double> = -24...6

    enum CodingKeys: String, CodingKey { case linked, left, right, preampDb }

    /// Bands that play on the right (or the left) channel
    func bands(right isRight: Bool) -> [EQBand] { isRight && !linked ? right : left }

    var activeBandCount: Int {
        let l = left.filter(\.enabled).count
        return linked ? l : max(l, right.filter(\.enabled).count)
    }

    var summary: String {
        let n = activeBandCount
        var text = n == 0 ? "no active bands" : "\(n) band\(n == 1 ? "" : "s")"
        if !linked { text += " · L/R separate" }
        if abs(preampDb) >= 0.05 { text += String(format: " · preamp %+.1f dB", preampDb) }
        return text
    }
}

extension EQSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        linked = try c.decodeIfPresent(Bool.self, forKey: .linked) ?? true
        left = try c.decodeIfPresent([EQBand].self, forKey: .left) ?? []
        right = try c.decodeIfPresent([EQBand].self, forKey: .right) ?? []
        preampDb = try c.decodeIfPresent(Double.self, forKey: .preampDb) ?? 0
    }
}

/// Settings of a Room / Speaker entry that are not files: correction type, equalizer and the
/// speaker settings of the top panel (output, level, cuts, mono, mid focus).
struct RoomSettings: Codable, Equatable {
    var correction: CorrectionType = .convolution
    var eq = EQSettings()
    var speaker: SpeakerSettings? = nil          // nil = not saved yet (takes the current values when first used)
    /// Faltung: Filter so verstärken, dass es mit Korrektur genauso laut ist wie ohne (BYPASS)
    var loudnessMatch = true

    enum CodingKeys: String, CodingKey { case correction, eq, speaker, loudnessMatch }
}

extension RoomSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        correction = try c.decodeIfPresent(CorrectionType.self, forKey: .correction) ?? .convolution
        eq = try c.decodeIfPresent(EQSettings.self, forKey: .eq) ?? EQSettings()
        speaker = try c.decodeIfPresent(SpeakerSettings.self, forKey: .speaker)
        loudnessMatch = try c.decodeIfPresent(Bool.self, forKey: .loudnessMatch) ?? true
    }
}

/// Top-panel settings that belong to a Room / Speaker or a speaker system and are recalled with it.
/// Global (for all): Room Correction on/off, virtual input, latency, meter, clock sync, options.
struct SpeakerSettings: Codable, Equatable {
    var outputUID: String? = nil                 // Room / Speaker only – a system has its own devices
    var gainDb: Double = -6
    var lowCutOn = false
    var lowCutHz: Double = 40
    var highCutOn = false
    var highCutHz: Double = 16000
    var cutSlope12 = true
    var mono = false
    var monoMode = 0
    var midFocus = false
    var midSlope12 = true
    var sampleRate: Double = 0                   // 0 = Auto (Rate des Ausgabegeräts bzw. des Players)

    enum CodingKeys: String, CodingKey {
        case outputUID, gainDb, lowCutOn, lowCutHz, highCutOn, highCutHz, cutSlope12, mono, monoMode, midFocus, midSlope12
        case sampleRate
    }
}

extension SpeakerSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        outputUID = try c.decodeIfPresent(String.self, forKey: .outputUID)
        gainDb = try c.decodeIfPresent(Double.self, forKey: .gainDb) ?? -6
        lowCutOn = try c.decodeIfPresent(Bool.self, forKey: .lowCutOn) ?? false
        lowCutHz = try c.decodeIfPresent(Double.self, forKey: .lowCutHz) ?? 40
        highCutOn = try c.decodeIfPresent(Bool.self, forKey: .highCutOn) ?? false
        highCutHz = try c.decodeIfPresent(Double.self, forKey: .highCutHz) ?? 16000
        cutSlope12 = try c.decodeIfPresent(Bool.self, forKey: .cutSlope12) ?? true
        mono = try c.decodeIfPresent(Bool.self, forKey: .mono) ?? false
        monoMode = try c.decodeIfPresent(Int.self, forKey: .monoMode) ?? 0
        midFocus = try c.decodeIfPresent(Bool.self, forKey: .midFocus) ?? false
        midSlope12 = try c.decodeIfPresent(Bool.self, forKey: .midSlope12) ?? true
        sampleRate = try c.decodeIfPresent(Double.self, forKey: .sampleRate) ?? 0
    }
}

/// Which kinds of correction run right now – shown under the Room / Speaker display.
struct ActiveCorrection: Equatable {
    var convolution = false
    var equalizer = false
}

// MARK: - Storage

/// Correction type and equalizer of every Room / Speaker entry
/// (~/Library/Application Support/Velar Core/RoomSettings.json, keyed by the entry's name).
/// Kept apart from the AppModel so dragging an EQ band only redraws the editor.
final class RoomSettingsStore: ObservableObject {
    static let shared = RoomSettingsStore()

    @Published private(set) var all: [String: RoomSettings] = [:]
    /// Called on the main thread after every change: entry name, old and new settings
    var onChange: ((String, RoomSettings, RoomSettings) -> Void)?
    private var saveWork: DispatchWorkItem?

    static var url: URL { RoomLibrary.baseURL.deletingLastPathComponent().appendingPathComponent("RoomSettings.json") }

    private init() {
        if let data = try? Data(contentsOf: Self.url),
           let decoded = try? JSONDecoder().decode([String: RoomSettings].self, from: data) {
            all = decoded
        }
    }

    func settings(for room: String) -> RoomSettings { all[room] ?? RoomSettings() }

    func update(_ room: String, _ change: (inout RoomSettings) -> Void) {
        let old = settings(for: room)
        var new = old
        change(&new)
        guard new != old else { return }
        all[room] = new
        scheduleSave()
        onChange?(room, old, new)
    }

    func rename(from oldName: String, to newName: String) {
        guard oldName != newName, let s = all[oldName] else { return }
        all[newName] = s
        all[oldName] = nil
        scheduleSave()
    }

    func remove(_ room: String) {
        guard all[room] != nil else { return }
        all[room] = nil
        scheduleSave()
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(all) else { return }
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.url, options: .atomic)
    }
}

// MARK: - Engine helpers

enum EQEngine {
    static func bands(_ list: [EQBand]) -> [VCEqBand] {
        list.prefix(EQSettings.maxBands).map { $0.clamped().engine }
    }

    /// New equalizer filter. mono: one speaker of a system (left or right bands), else stereo.
    static func makeFilter(_ eq: EQSettings, mono: Bool, right: Bool) -> OpaquePointer? {
        let l = bands(mono ? eq.bands(right: right) : eq.left)
        let r = bands(eq.bands(right: true))
        return l.withUnsafeBufferPointer { pl in
            r.withUnsafeBufferPointer { pr in
                vc_filter_create_eq(pl.baseAddress, Int32(pl.count), pr.baseAddress, Int32(pr.count),
                                    Float(eq.preampDb), mono ? 1 : 0)
            }
        }
    }

    /// Changes the running equalizer in place (slot -1 = stereo / whole system, 0… = speaker).
    /// false = there is no equalizer in that slot – build it anew.
    static func update(slot: Int, _ eq: EQSettings, mono: Bool, right: Bool) -> Bool {
        let l = bands(mono ? eq.bands(right: right) : eq.left)
        let r = bands(eq.bands(right: true))
        return l.withUnsafeBufferPointer { pl in
            r.withUnsafeBufferPointer { pr in
                vc_engine_update_eq(Int32(slot), pl.baseAddress, Int32(pl.count), pr.baseAddress, Int32(pr.count),
                                    Float(eq.preampDb)) == 0
            }
        }
    }
}

// MARK: - Response (for the plot – same design as in the engine)

enum EQMath {
    static func bandDb(_ b: EQBand, at f: Double, sampleRate sr: Double) -> Double {
        var eb = b.clamped().engine
        eb.enabled = 1
        var re = 0.0, im = 0.0
        vc_eq_response(&eb, sr, f, &re, &im)
        return 10 * log10(max(re * re + im * im, 1e-30))
    }

    /// Magnitude of all enabled bands plus preamp, in dB
    static func totalDb(_ bands: [EQBand], preampDb: Double, at f: Double, sampleRate sr: Double) -> Double {
        var re = 1.0, im = 0.0
        for b in bands.prefix(EQSettings.maxBands) where b.enabled {
            var eb = b.clamped().engine
            var r = 0.0, i = 0.0
            vc_eq_response(&eb, sr, f, &r, &i)
            let nr = re * r - im * i, ni = re * i + im * r
            re = nr; im = ni
        }
        return 10 * log10(max(re * re + im * im, 1e-30)) + preampDb
    }

    /// Highest boost of the bands (without preamp) – for “Auto” headroom
    static func maxBoostDb(_ bands: [EQBand], sampleRate sr: Double) -> Double {
        var top = 0.0
        for k in 0..<240 {
            let f = 20 * pow(1000.0, Double(k) / 239)
            top = max(top, totalDb(bands, preampDb: 0, at: f, sampleRate: sr))
        }
        return top
    }
}

// MARK: - Import (REW, Equalizer APO, miniDSP-style text)

/// Reads filter lists such as
///   `Filter  1: ON  PK  Fc   63.0 Hz  Gain  -5.0 dB  Q  4.00`   (REW)
///   `Preamp: -6.5 dB` · `Channel: L` · `Filter: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.71`   (Equalizer APO)
enum EQImport {
    struct Result {
        var left: [EQBand] = []
        var right: [EQBand] = []
        var separateChannels = false
        var preampDb: Double? = nil
        var skipped = 0
        var total: Int { separateChannels ? max(left.count, right.count) : left.count }
    }

    static func parse(_ text: String) -> Result {
        var res = Result()
        var toLeft = true, toRight = true            // current “Channel:” section
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("*") { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("preamp") {
                if let v = firstNumber(in: line) { res.preampDb = v }
                continue
            }
            if lower.hasPrefix("channel") {
                let rest = lower.drop { $0 != ":" }.dropFirst().split { $0 == " " || $0 == "," || $0 == "\t" }.map(String.init)
                let all = rest.isEmpty || rest.contains("all")
                toLeft = all || rest.contains("l") || rest.contains("1")
                toRight = all || rest.contains("r") || rest.contains("2")
                if !(toLeft && toRight) { res.separateChannels = true }
                continue
            }
            guard lower.hasPrefix("filter") else { continue }
            guard let band = parseFilter(line) else {
                if isRealFilter(line) { res.skipped += 1 }          // Kopfzeilen und leere Plätze („OFF None“) zählen nicht
                continue
            }
            if toLeft { if res.left.count < EQSettings.maxBands { res.left.append(band) } else { res.skipped += 1 } }
            if toRight {
                var b = band; b.id = UUID()
                if res.right.count < EQSettings.maxBands { res.right.append(b) } else if !toLeft { res.skipped += 1 }
            }
        }
        if !res.separateChannels { res.right = [] }
        return res
    }

    /// One `Filter …` line. nil = empty slot (`OFF None`) or a type this equalizer does not have.
    static func parseFilter(_ line: String) -> EQBand? {
        let tokens = line.split { $0 == " " || $0 == "\t" || $0 == ":" }.map(String.init)
        guard let onIndex = tokens.firstIndex(where: { ["on", "off"].contains($0.lowercased()) }),
              onIndex + 1 < tokens.count else { return nil }
        let enabled = tokens[onIndex].lowercased() == "on"
        let code = tokens[onIndex + 1].uppercased()
        let type: EQBandType
        switch code {
        case "PK", "PEQ", "MODAL":       type = .peak
        case "LS", "LSC", "LSQ", "LSH":  type = .lowShelf
        case "HS", "HSC", "HSQ", "HSH":  type = .highShelf
        case "HP", "HPQ":                type = .highPass
        case "LP", "LPQ":                type = .lowPass
        case "NO", "NOTCH":              type = .notch
        default:                         return nil
        }
        func value(after key: String) -> Double? {
            guard let i = tokens.firstIndex(where: { $0.lowercased() == key }) else { return nil }
            for t in tokens[(i + 1)...] { if let v = number(t) { return v } }
            return nil
        }
        guard let fc = value(after: "fc"), fc > 0 else { return nil }
        var q = value(after: "q") ?? type.defaultQ
        if tokens.contains(where: { $0.lowercased() == "bw" }), let bw = value(after: "oct") ?? value(after: "bw"), bw > 0 {
            let p = pow(2.0, bw)                    // bandwidth in octaves → Q
            q = sqrt(p) / (p - 1)
        }
        let gain = value(after: "gain") ?? 0
        return EQBand(type: type, freqHz: fc, gainDb: gain, q: q, enabled: enabled).clamped()
    }

    /// A filter line with a type (not a heading like “Filter Settings file”, not an empty slot “OFF None”)
    private static func isRealFilter(_ line: String) -> Bool {
        let tokens = line.split { $0 == " " || $0 == "\t" || $0 == ":" }.map { $0.lowercased() }
        guard let i = tokens.firstIndex(where: { $0 == "on" || $0 == "off" }), i + 1 < tokens.count else { return false }
        return tokens[i + 1] != "none"
    }

    private static func number(_ token: String) -> Double? {
        Double(token.replacingOccurrences(of: ",", with: "."))
    }

    private static func firstNumber(in line: String) -> Double? {
        let tokens = line.split { $0 == " " || $0 == "\t" || $0 == ":" }.map(String.init)
        for t in tokens { if let v = number(t) { return v } }
        return nil
    }
}
