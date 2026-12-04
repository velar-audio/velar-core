// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import Foundation
import CEngine

/// Welcher Kanal eine Filterdatei ist – aus Kanalzahl und Dateiname erkannt.
enum ChannelSide: String, Hashable {
    case stereo = "Stereo (L+R)"
    case left   = "Left"
    case right  = "Right"
    case mono   = "Mono (both)"
}

struct IRFile: Identifiable, Hashable {
    let url: URL
    let sampleRate: Int
    let channels: Int
    let frames: Int
    let side: ChannelSide
    var id: URL { url }
    var name: String { url.lastPathComponent }
    var durationText: String {
        guard sampleRate > 0 else { return "" }
        let ms = Double(frames) / Double(sampleRate) * 1000
        return ms >= 1000 ? String(format: "%d Taps · %.2f s", frames, ms / 1000)
                          : String(format: "%d Taps · %.0f ms", frames, ms)
    }
}

struct Room: Identifiable, Hashable {
    var name: String
    var url: URL
    var files: [IRFile]
    var id: String { name }
}

/// Fertiges Paar aus linkem und rechtem Filter für eine Sample-Rate.
struct FilterPair: Hashable {
    let sampleRate: Int
    let left: IRFile
    let leftChannel: Int32
    let right: IRFile
    let rightChannel: Int32
    let note: String?

    var description: String {
        if left == right {
            return left.side == .stereo ? "\(left.name) (L/R)" : "\(left.name) (both channels)"
        }
        return "L: \(left.name) · R: \(right.name)"
    }
}

/// Auswahl für die aktuell laufende Rate (ggf. umgerechnet).
struct FilterChoice {
    let targetRate: Int
    let pair: FilterPair
    var isResampled: Bool { pair.sampleRate != targetRate }
}

enum RoomLibrary {
    static let standardRates = [44100, 48000, 88200, 96000, 176400, 192000]

    /// Datenordner: ~/Library/Application Support/Velar Core/
    static let folderName = "Velar Core"

    static let baseURL: URL = {
        let fm = FileManager.default
        let app = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folderName, isDirectory: true)
        let current = app.appendingPathComponent("Rooms", isDirectory: true)
        let legacy = app.appendingPathComponent("Räume", isDirectory: true)   // folder name of version 1.0/1.1
        if !fm.fileExists(atPath: current.path), fm.fileExists(atPath: legacy.path) {
            if (try? fm.moveItem(at: legacy, to: current)) == nil { return legacy }
        }
        return current
    }()

    private static var probeCache: [String: (Date, IRFile?)] = [:]
    private static let probeLock = NSLock()          // scan() may run on a background queue

    // MARK: Scannen

    static func scan() -> [Room] {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let dirs = (try? fm.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        return dirs
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map { Room(name: $0.lastPathComponent, url: $0, files: scanFiles(in: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func scanFiles(in dir: URL) -> [IRFile] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                  options: [.skipsHiddenFiles])) ?? []
        return items
            .filter { ["wav", "wave"].contains($0.pathExtension.lowercased()) }
            .compactMap(probe)
            .sorted { ($0.sampleRate, $0.name) < ($1.sampleRate, $1.name) }
    }

    private static func probe(_ url: URL) -> IRFile? {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        probeLock.lock()
        let cached = probeCache[url.path]
        probeLock.unlock()
        if let cached, cached.0 == mtime { return cached.1 }
        var info = VCWavInfo()
        var file: IRFile? = nil
        if vc_wav_info(url.path, &info) == 0, info.sampleRate > 0, info.frames > 0 {
            file = IRFile(url: url, sampleRate: Int(info.sampleRate), channels: Int(info.channels),
                          frames: Int(info.frames), side: detectSide(url: url, channels: Int(info.channels)))
        }
        probeLock.lock()
        probeCache[url.path] = (mtime, file)
        probeLock.unlock()
        return file
    }

    /// Erkennt L/R am Dateinamen: "L", "left", "links", "li" bzw. "R", "right", "rechts", "re"
    /// als eigenes Wort (z. B. "Wohnzimmer_L_48k.wav", "filter-right 96000.wav", "L48.wav").
    static func detectSide(url: URL, channels: Int) -> ChannelSide {
        if channels >= 2 { return .stereo }
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        let tokens = stem.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        func matches(_ words: [String]) -> Bool {
            tokens.contains { tok in
                words.contains { w in
                    tok == w || (tok.hasPrefix(w) && tok.dropFirst(w.count).allSatisfy(\.isNumber))
                }
            }
        }
        let isLeft = matches(["l", "left", "links", "li"])
        let isRight = matches(["r", "right", "rechts", "re"])
        if isLeft && !isRight { return .left }
        if isRight && !isLeft { return .right }
        return .mono
    }

    // MARK: Zuordnung

    /// Ein L/R-Paar pro vorhandener Sample-Rate.
    static func pairs(for room: Room) -> [Int: FilterPair] {
        var result: [Int: FilterPair] = [:]
        for (rate, files) in Dictionary(grouping: room.files, by: \.sampleRate) {
            let stereo = files.filter { $0.side == .stereo }
            let lefts  = files.filter { $0.side == .left }
            let rights = files.filter { $0.side == .right }
            let monos  = files.filter { $0.side == .mono }
            var note: String? = nil

            if let s = stereo.first {
                if files.count > 1 { note = "Several files – using \(s.name)" }
                result[rate] = FilterPair(sampleRate: rate, left: s, leftChannel: 0, right: s, rightChannel: 1, note: note)
                continue
            }
            guard let l = lefts.first ?? monos.first ?? rights.first,
                  let r = rights.first ?? monos.first ?? lefts.first else { continue }
            if lefts.count > 1 || rights.count > 1 || monos.count > 1 {
                note = "Several files for this rate – using: \(l.name)\(l == r ? "" : " / \(r.name)")"
            } else if lefts.isEmpty != rights.isEmpty && monos.isEmpty {
                note = "Only one channel present – used for both sides"
            }
            result[rate] = FilterPair(sampleRate: rate, left: l, leftChannel: 0, right: r, rightChannel: 0, note: note)
        }
        return result
    }

    /// Wählt das Filter für eine Rate: exakt, sonst die nächstliegende Rate
    /// (bevorzugt aus derselben Familie 44,1/88,2/176,4 bzw. 48/96/192), die dann umgerechnet wird.
    static func choice(for room: Room, rate: Int) -> FilterChoice? {
        let all = pairs(for: room)
        if let exact = all[rate] { return FilterChoice(targetRate: rate, pair: exact) }
        guard !all.isEmpty else { return nil }
        func family(_ r: Int) -> Int { r % 11025 == 0 ? 0 : 1 }
        let candidates = all.keys.filter { family($0) == family(rate) }
        let pool = candidates.isEmpty ? Array(all.keys) : candidates
        let best = pool.min { a, b in
            let da = abs(log(Double(a) / Double(rate))), db = abs(log(Double(b) / Double(rate)))
            return da == db ? a > b : da < db           // bei Gleichstand höhere Rate
        }!
        return FilterChoice(targetRate: rate, pair: all[best]!)
    }

    // MARK: Dateiverwaltung

    static func createRoom(named base: String) -> String? {
        let fm = FileManager.default
        var name = base, n = 2
        while fm.fileExists(atPath: baseURL.appendingPathComponent(name).path) { name = "\(base) \(n)"; n += 1 }
        do { try fm.createDirectory(at: baseURL.appendingPathComponent(name), withIntermediateDirectories: true) }
        catch { return nil }
        return name
    }

    static func rename(_ room: Room, to newName: String) throws -> String {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty, !clean.hasPrefix(".") else {
            throw NSError(domain: "Velar Core", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid name"])
        }
        if clean == room.name { return clean }
        let target = baseURL.appendingPathComponent(clean, isDirectory: true)
        if clean.lowercased() != room.name.lowercased(), FileManager.default.fileExists(atPath: target.path) {
            throw NSError(domain: "Velar Core", code: 2, userInfo: [NSLocalizedDescriptionKey: "“\(clean)” already exists"])
        }
        if clean.lowercased() == room.name.lowercased() {
            // only the case changes: go through a temporary name (APFS is case-insensitive)
            let temp = baseURL.appendingPathComponent(".rename-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.moveItem(at: room.url, to: temp)
            try FileManager.default.moveItem(at: temp, to: target)
            return clean
        }
        try FileManager.default.moveItem(at: room.url, to: target)
        return clean
    }

    /// Kopiert WAV-Dateien in den Raum-Ordner. Rückgabe: Anzahl übernommener Dateien.
    @discardableResult
    static func importFiles(_ urls: [URL], into room: Room) -> Int {
        let fm = FileManager.default
        var count = 0
        for src in urls where ["wav", "wave"].contains(src.pathExtension.lowercased()) {
            let stem = src.deletingPathExtension().lastPathComponent, ext = src.pathExtension
            var dst = room.url.appendingPathComponent(src.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dst.path) {
                dst = room.url.appendingPathComponent("\(stem) \(n).\(ext)"); n += 1
            }
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            if (try? fm.copyItem(at: src, to: dst)) != nil { count += 1 }
        }
        return count
    }
}
