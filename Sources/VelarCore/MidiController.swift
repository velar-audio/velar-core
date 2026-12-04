// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import Foundation
import Combine
import QuartzCore
import CEngine

/// What a MIDI control can drive.
struct MidiTarget: Identifiable, Hashable {
    enum Kind { case continuous, toggle, trigger }
    let id: String
    let title: String
    let kind: Kind
    let group: String
}

/// One assignment: which MIDI control, and how its values are interpreted.
struct MidiBinding: Codable, Hashable {
    enum Message: String, Codable { case cc, note }
    /// Buttons: toggle on every press, or follow the value (≥ 64 / Note On = on).
    enum ButtonMode: String, Codable, CaseIterable { case toggle, follow }
    /// Faders: absolute 0…127, or relative encoder (two's complement: 1…63 up, 65…127 down).
    enum FaderMode: String, Codable, CaseIterable { case absolute, relative }

    var message: Message
    var channel: Int          // 0…15
    var number: Int           // CC or note number
    var buttonMode: ButtonMode = .toggle
    var faderMode: FaderMode = .absolute

    var label: String { "\(message == .cc ? "CC" : "Note") \(number) · Ch \(channel + 1)" }
}

/// MIDI input, controller selection, learn mode and dispatch to the app.
final class MidiController: ObservableObject {
    static let shared = MidiController()

    struct Source: Identifiable, Hashable {
        let uid: Int32
        let name: String
        var id: String { "uid:\(uid)" }
    }
    typealias Destination = Source

    @Published private(set) var sources: [Source] = []
    /// "off", "all" or "uid:<n>"
    @Published var selection: String {
        didSet { defaults.set(selection, forKey: "midiSource"); connect() }
    }
    @Published private(set) var destinations: [Destination] = []
    /// Feedback target: "off", "virtual" (port „Velar Core Out“) or "uid:<n>"
    @Published var feedbackSelection: String {
        didSet { defaults.set(feedbackSelection, forKey: "midiFeedback"); applyFeedbackTarget(); syncFeedback(force: true) }
    }
    @Published private(set) var feedbackAvailable = false
    @Published private(set) var bindings: [String: MidiBinding] = [:]
    @Published var learning: String?
    @Published private(set) var lastMessage = "—"
    @Published private(set) var connectedCount = 0
    @Published private(set) var available = false

    private let defaults = UserDefaults.standard
    private var lastSent: [String: Int] = [:]                  // target -> last value sent
    private var recentlySent: [UInt32: CFTimeInterval] = [:]   // echo protection
    private var stateObserver: AnyCancellable?

    private init() {
        selection = UserDefaults.standard.string(forKey: "midiSource") ?? "all"
        feedbackSelection = UserDefaults.standard.string(forKey: "midiFeedback") ?? "virtual"
        if let data = UserDefaults.standard.data(forKey: "midiBindings"),
           let decoded = try? JSONDecoder().decode([String: MidiBinding].self, from: data) {
            bindings = decoded
        }
    }

    // MARK: Targets

    static let fixedTargets: [MidiTarget] = [
        MidiTarget(id: "lowCut.freq",  title: "Low Cut – Frequency",  kind: .continuous, group: "Faders"),
        MidiTarget(id: "highCut.freq", title: "High Cut – Frequency", kind: .continuous, group: "Faders"),
        MidiTarget(id: "level",        title: "Level",                kind: .continuous, group: "Faders"),
        MidiTarget(id: "lowCut.on",    title: "Low Cut – On/Off",     kind: .toggle,     group: "Keys"),
        MidiTarget(id: "highCut.on",   title: "High Cut – On/Off",    kind: .toggle,     group: "Keys"),
        MidiTarget(id: "mono",         title: "Mono",                 kind: .toggle,     group: "Keys"),
        MidiTarget(id: "monoMode.next",title: "Mono Mode – Next (Dual / L / R)", kind: .trigger, group: "Keys"),
        MidiTarget(id: "midFocus",     title: "Mid Focus",            kind: .toggle,     group: "Keys"),
        MidiTarget(id: "bypass",       title: "Bypass",               kind: .toggle,     group: "Keys"),
        MidiTarget(id: "room.next",    title: "Next Room / Speaker",     kind: .trigger, group: "Room / Speaker"),
        MidiTarget(id: "room.prev",    title: "Previous Room / Speaker", kind: .trigger, group: "Room / Speaker"),
        MidiTarget(id: "meter.mode",   title: "Meter Mode – LUFS-I (off = dBFS)", kind: .toggle, group: "Meter"),
        MidiTarget(id: "meter.reset",  title: "Reset Integrated Loudness", kind: .trigger, group: "Meter"),
    ]

    func roomTargets(_ rooms: [Room]) -> [MidiTarget] {
        rooms.map { MidiTarget(id: "room:\($0.name)", title: "Select “\($0.name)”", kind: .trigger, group: "Room / Speaker") }
    }

    // MARK: Lifecycle

    func start() {
        let status = vc_midi_init({ status, d1, d2, _ in
            DispatchQueue.main.async { MidiController.shared.handle(status: status, data1: d1, data2: d2) }
        }, { _ in
            DispatchQueue.main.async { MidiController.shared.refreshSources(reconnect: true) }
        }, nil)
        available = status == 0
        refreshSources(reconnect: true)
        // send the state whenever something in the app changes (after the change is applied)
        stateObserver = AppModel.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncFeedback() }
    }

    func refreshSources(reconnect: Bool = false) {
        guard available else { return }
        let n = vc_midi_source_count()
        var list: [Source] = []
        for i in 0..<n {
            list.append(Source(uid: vc_midi_source_uid(i), name: String(cString: vc_midi_source_name(i))))
        }
        if list != sources { sources = list }

        let m = vc_midi_dest_count()
        var dests: [Destination] = []
        for i in 0..<m {
            dests.append(Destination(uid: vc_midi_dest_uid(i), name: String(cString: vc_midi_dest_name(i))))
        }
        if dests != destinations { destinations = dests }

        if reconnect {
            connect()
            applyFeedbackTarget()
            syncFeedback(force: true)
        }
    }

    private func connect() {
        guard available else { connectedCount = 0; return }
        vc_midi_set_virtual_input(selection == "off" ? 0 : 1)
        switch selection {
        case "off":
            vc_midi_connect(Int32.min)          // matches nothing -> disconnects all
            connectedCount = 0
        case "all":
            connectedCount = Int(vc_midi_connect(0))
        default:
            let uid = Int32(selection.dropFirst(4)) ?? Int32.min
            connectedCount = max(0, Int(vc_midi_connect(uid)))
        }
    }

    // MARK: Bindings

    func setButtonMode(_ mode: MidiBinding.ButtonMode, for target: String) {
        guard var b = bindings[target] else { return }
        b.buttonMode = mode
        bindings[target] = b
        save()
    }

    func setFaderMode(_ mode: MidiBinding.FaderMode, for target: String) {
        guard var b = bindings[target] else { return }
        b.faderMode = mode
        bindings[target] = b
        save()
    }

    func clear(_ target: String) {
        bindings[target] = nil
        lastSent[target] = nil
        if learning == target { learning = nil }
        save()
    }

    func clearAll() {
        bindings = [:]
        lastSent = [:]
        learning = nil
        save()
    }

    func toggleLearn(_ target: String) {
        learning = learning == target ? nil : target
    }

    /// Keeps per-room assignments when a room / speaker is renamed.
    func renameRoomTarget(from old: String, to new: String) {
        guard let b = bindings.removeValue(forKey: "room:\(old)") else { return }
        bindings["room:\(new)"] = b
        lastSent["room:\(old)"] = nil
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(bindings) { defaults.set(data, forKey: "midiBindings") }
    }

    // MARK: Incoming messages (main thread)

    func handle(status: UInt8, data1: UInt8, data2: UInt8) {
        let type = status & 0xF0
        let channel = Int(status & 0x0F)
        let message: MidiBinding.Message
        var value = Int(data2)
        switch type {
        case 0xB0: message = .cc
        case 0x90: message = .note
        case 0x80: message = .note; value = 0
        default:
            lastMessage = String(format: "Status %02X · Ch %d (not assignable)", type, channel + 1)
            return
        }
        let number = Int(data1)
        // Echo protection: ignore what we sent ourselves a moment ago (e.g. via a shared IAC bus)
        let key = UInt32(status) << 16 | UInt32(data1) << 8 | UInt32(data2)
        if let t = recentlySent[key], CACurrentMediaTime() - t < 0.25 { return }
        lastMessage = "\(message == .cc ? "CC" : "Note") \(number) = \(value) · Ch \(channel + 1)"

        if let target = learning {
            if message == .note && value == 0 { return }                 // wait for the press, not the release
            var binding = MidiBinding(message: message, channel: channel, number: number)
            if let old = bindings[target] {
                binding.buttonMode = old.buttonMode
                binding.faderMode = old.faderMode
            }
            // one physical control drives one function
            for (key, b) in bindings where b.message == message && b.channel == channel && b.number == number {
                bindings[key] = nil
            }
            bindings[target] = binding
            learning = nil
            save()
            lastSent[target] = nil
            syncFeedback()
            return
        }

        for (target, b) in bindings where b.message == message && b.channel == channel && b.number == number {
            AppModel.shared.applyMidi(target: target, value: value, binding: b)
        }
    }
}

// MARK: - Feedback to the controller

extension MidiController {
    func applyFeedbackTarget() {
        guard available else { feedbackAvailable = false; return }
        let ok: Int32
        switch feedbackSelection {
        case "off":     ok = vc_midi_set_feedback(0, 0)
        case "virtual": ok = vc_midi_set_feedback(1, 0)
        default:        ok = vc_midi_set_feedback(2, Int32(feedbackSelection.dropFirst(4)) ?? Int32.min)
        }
        feedbackAvailable = ok == 1
        lastSent = [:]
    }

    /// Sends the current state of every assigned function that changed since the last call.
    /// Toggles: 127 = on, 0 = off (notes: velocity 127 / 0). Faders: position 0…127.
    /// Room buttons: 127 for the active room / speaker.
    func syncFeedback(force: Bool = false) {
        guard available, feedbackAvailable, feedbackSelection != "off" else { return }
        if force { lastSent = [:] }
        let now = CACurrentMediaTime()
        recentlySent = recentlySent.filter { now - $0.value < 1 }
        for (target, b) in bindings {
            guard let value = feedbackValue(for: target) else { continue }
            if lastSent[target] == value { continue }
            lastSent[target] = value
            let status = UInt8((b.message == .cc ? 0xB0 : 0x90) | (b.channel & 0x0F))
            let d1 = UInt8(b.number & 0x7F), d2 = UInt8(value & 0x7F)
            if vc_midi_send(status, d1, d2) == 0 {
                recentlySent[UInt32(status) << 16 | UInt32(d1) << 8 | UInt32(d2)] = now
            }
        }
    }

    func feedbackValue(for target: String) -> Int? {
        let app = AppModel.shared
        func pos(_ hz: Double, _ r: ClosedRange<Double>) -> Int {
            Int((log(hz / r.lowerBound) / log(r.upperBound / r.lowerBound) * 127).rounded())
        }
        func onOff(_ on: Bool) -> Int { on ? 127 : 0 }
        switch target {
        case "lowCut.freq":  return pos(app.lowCutHz, AppModel.lowCutRange)
        case "highCut.freq": return pos(app.highCutHz, AppModel.highCutRange)
        case "level":        return Int(((app.gainDb + 24) / 30 * 127).rounded())
        case "lowCut.on":    return onOff(app.lowCutOn)
        case "highCut.on":   return onOff(app.highCutOn)
        case "mono":         return onOff(app.mono)
        case "midFocus":     return onOff(app.midFocus)
        case "bypass":       return onOff(!app.enabled)
        case "meter.mode":   return onOff(app.meterMode == .lufsI)
        default:
            if target.hasPrefix("room:") { return onOff(!app.isSystemMode && app.activeRoomName == String(target.dropFirst(5))) }
            return nil                                            // next/prev/reset: no state
        }
    }
}
