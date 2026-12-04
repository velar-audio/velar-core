// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import Foundation
import CEngine

// MARK: - Model

/// Which part of the program a speaker plays.
enum SpeakerSource: Int, Codable, CaseIterable, Identifiable {
    case left = 0, right = 1, mono = 2
    var id: Int { rawValue }
    var title: String { ["Left", "Right", "L+R (Mono)"][rawValue] }
    var short: String { ["L", "R", "L+R"][rawValue] }
}

/// Crossover filter types (same order as VC_XO_* in the engine).
enum CrossoverType: Int, Codable, CaseIterable, Identifiable {
    case off = 0, bw6, bw12, lr12, bw18, bw24, lr24, lr48
    var id: Int { rawValue }
    var title: String {
        ["Off", "Butterworth 6 dB/oct", "Butterworth 12 dB/oct", "Linkwitz-Riley 12 dB/oct",
         "Butterworth 18 dB/oct", "Butterworth 24 dB/oct", "Linkwitz-Riley 24 dB/oct", "Linkwitz-Riley 48 dB/oct"][rawValue]
    }
    var short: String { ["Off", "BW 6", "BW 12", "LR 12", "BW 18", "BW 24", "LR 24", "LR 48"][rawValue] }
}

/// Which side of a Room / Speaker entry is used as the speaker's correction (left/right WAV file or EQ bands).
enum CorrectionSide: Int, Codable, CaseIterable, Identifiable {
    case auto = 0, left, right
    var id: Int { rawValue }
    var title: String { ["Auto (by source)", "Left side", "Right side"][rawValue] }
}

struct SpeakerConfig: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var deviceUID: String = ""
    var channel: Int = 1                       // 1-based channel of the device
    var source: SpeakerSource = .left
    var hpType: CrossoverType = .off
    var hpHz: Double = 80
    var lpType: CrossoverType = .off
    var lpHz: Double = 2000
    var correction: String? = nil              // Room / Speaker entry (its type: convolution or EQ), nil = none
    var correctionSide: CorrectionSide = .auto
    var gainDb: Double = 0
    var delayMs: Double = 0
    var invert = false
    var mute = false

    /// Everything that needs a rebuild of the engine system (routing, filters). The rest changes live.
    struct Structure: Equatable {
        let id: UUID, deviceUID: String, channel: Int, source: SpeakerSource
        let correction: String?, correctionSide: CorrectionSide
    }
    var structure: Structure {
        Structure(id: id, deviceUID: deviceUID, channel: channel, source: source,
                  correction: correction, correctionSide: correctionSide)
    }

    /// Which side of the Room / Speaker entry is used (WAV file or EQ bands)
    var usesRightFilter: Bool { correctionSide == .right || (correctionSide == .auto && source == .right) }

    func engineParams(outChannel: Int) -> VCSpeaker {
        VCSpeaker(outChannel: Int32(outChannel), source: Int32(source.rawValue),
                  hpType: Int32(hpType.rawValue), hpHz: Float(hpHz),
                  lpType: Int32(lpType.rawValue), lpHz: Float(lpHz),
                  gainDb: Float(gainDb), delayMs: Float(delayMs),
                  invert: invert ? 1 : 0, mute: mute ? 1 : 0)
    }
}

/// Where the convolution correction of a system is applied.
enum SystemCorrectionMode: String, Codable, CaseIterable, Identifiable {
    case wholeSystem, perSpeaker
    var id: String { rawValue }
    var title: String { self == .wholeSystem ? "Whole system" : "Per speaker" }
}

struct SpeakerSystem: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var speakers: [SpeakerConfig] = []
    /// Whole system: one L/R correction (Room / Speaker entry: convolution or equalizer) before the crossover.
    /// Per speaker: every speaker has its own correction (SpeakerConfig.correction).
    var correctionMode: SystemCorrectionMode = .perSpeaker
    var globalCorrection: String? = nil
    /// Level, cuts, mono, mid focus of the top panel – recalled when the system is chosen
    var speakerSettings: SpeakerSettings? = nil

    enum CodingKeys: String, CodingKey { case id, name, speakers, correctionMode, globalCorrection, speakerSettings }

    /// Changes of this key need a rebuild of the engine system (new filters)
    var correctionKey: String {
        correctionMode == .wholeSystem ? "whole:" + (globalCorrection ?? "") : "speaker"
    }
    /// Room / Speaker entries this system uses as filters
    var usedRooms: Set<String> {
        correctionMode == .wholeSystem ? Set([globalCorrection].compactMap { $0 })
                                       : Set(speakers.compactMap(\.correction))
    }

    /// Output devices in the order of first use (= channel order of the combined device)
    var deviceUIDs: [String] {
        var seen = Set<String>(), list: [String] = []
        for s in speakers where !s.deviceUID.isEmpty && seen.insert(s.deviceUID).inserted { list.append(s.deviceUID) }
        return list
    }
}

extension SpeakerSystem {
    /// Tolerant reading: files from older versions (without correction mode) still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "System"
        speakers = try c.decodeIfPresent([SpeakerConfig].self, forKey: .speakers) ?? []
        correctionMode = try c.decodeIfPresent(SystemCorrectionMode.self, forKey: .correctionMode) ?? .perSpeaker
        globalCorrection = try c.decodeIfPresent(String.self, forKey: .globalCorrection)
        speakerSettings = try c.decodeIfPresent(SpeakerSettings.self, forKey: .speakerSettings)
    }
}

// MARK: - Storage

enum SystemStore {
    /// ~/Library/Application Support/Velar Core/Systems.json
    static var url: URL { RoomLibrary.baseURL.deletingLastPathComponent().appendingPathComponent("Systems.json") }

    static func load() -> [SpeakerSystem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SpeakerSystem].self, from: data)) ?? []
    }

    static func save(_ systems: [SpeakerSystem]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(systems) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Templates

enum SystemTemplate: String, CaseIterable, Identifiable {
    case stereo = "2.0 Stereo (full range)"
    case stereoSub = "2.1 Stereo + Subwoofer"
    case twoWay = "2-Way Stereo (woofer / tweeter)"
    case twoWaySub = "2-Way Stereo + Subwoofer"
    case threeWay = "3-Way Stereo (woofer / mid / tweeter)"
    case empty = "Empty"
    var id: String { rawValue }

    func speakers(device: String) -> [SpeakerConfig] {
        func spk(_ name: String, _ ch: Int, _ src: SpeakerSource,
                 hp: CrossoverType = .off, hpHz: Double = 80,
                 lp: CrossoverType = .off, lpHz: Double = 2000) -> SpeakerConfig {
            SpeakerConfig(name: name, deviceUID: device, channel: ch, source: src,
                          hpType: hp, hpHz: hpHz, lpType: lp, lpHz: lpHz)
        }
        switch self {
        case .stereo:
            return [spk("Left", 1, .left), spk("Right", 2, .right)]
        case .stereoSub:
            return [spk("Left", 1, .left, hp: .lr24, hpHz: 80),
                    spk("Right", 2, .right, hp: .lr24, hpHz: 80),
                    spk("Subwoofer", 3, .mono, lp: .lr24, lpHz: 80)]
        case .twoWay:
            return [spk("Woofer L", 1, .left, lp: .lr24, lpHz: 2500),
                    spk("Woofer R", 2, .right, lp: .lr24, lpHz: 2500),
                    spk("Tweeter L", 3, .left, hp: .lr24, hpHz: 2500),
                    spk("Tweeter R", 4, .right, hp: .lr24, hpHz: 2500)]
        case .twoWaySub:
            return [spk("Woofer L", 1, .left, hp: .lr24, hpHz: 80, lp: .lr24, lpHz: 2500),
                    spk("Woofer R", 2, .right, hp: .lr24, hpHz: 80, lp: .lr24, lpHz: 2500),
                    spk("Tweeter L", 3, .left, hp: .lr24, hpHz: 2500),
                    spk("Tweeter R", 4, .right, hp: .lr24, hpHz: 2500),
                    spk("Subwoofer", 5, .mono, lp: .lr24, lpHz: 80)]
        case .threeWay:
            return [spk("Woofer L", 1, .left, lp: .lr24, lpHz: 300),
                    spk("Woofer R", 2, .right, lp: .lr24, lpHz: 300),
                    spk("Mid L", 3, .left, hp: .lr24, hpHz: 300, lp: .lr24, lpHz: 3000),
                    spk("Mid R", 4, .right, hp: .lr24, hpHz: 300, lp: .lr24, lpHz: 3000),
                    spk("Tweeter L", 5, .left, hp: .lr24, hpHz: 3000),
                    spk("Tweeter R", 6, .right, hp: .lr24, hpHz: 3000)]
        case .empty:
            return []
        }
    }
}

// MARK: - Response of the crossover (for the plot in the settings)

/// Complex frequency response of a speaker's crossover, gain, polarity and delay – the same
/// filter design as in the engine (xover.c), so the plot shows exactly what is played.
enum CrossoverMath {
    struct Complex { var re: Double; var im: Double }

    static func response(_ s: SpeakerConfig, at f: Double, sampleRate sr: Double) -> Complex {
        var h = Complex(re: 1, im: 0)
        if s.mute { return Complex(re: 0, im: 0) }
        let stages: [(CrossoverType, Double, Int32)] = [(s.hpType, s.hpHz, 1), (s.lpType, s.lpHz, 0)]
        for (type, hz, highpass) in stages where type != .off {
            var re = 0.0, im = 0.0
            vc_crossover_response(Int32(type.rawValue), highpass, hz, sr, f, &re, &im)
            h = Complex(re: h.re * re - h.im * im, im: h.re * im + h.im * re)
        }
        let g = pow(10, s.gainDb / 20) * (s.invert ? -1 : 1)
        let phi = -2 * Double.pi * f * s.delayMs / 1000
        let c = cos(phi), sn = sin(phi)
        return Complex(re: g * (h.re * c - h.im * sn), im: g * (h.re * sn + h.im * c))
    }

    static func db(_ c: Complex) -> Double {
        let m = c.re * c.re + c.im * c.im
        return m > 1e-30 ? 10 * log10(m) : -300
    }
}
