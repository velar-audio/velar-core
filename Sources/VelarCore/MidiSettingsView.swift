// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI

/// Settings › MIDI Control: controller selection and learn-based mapping.
struct MidiSettingsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var midi = MidiController.shared
    @State private var confirmClear = false

    private struct TargetGroup: Identifiable {
        let title: String
        let targets: [MidiTarget]
        var id: String { title }
    }

    private var groups: [TargetGroup] {
        let all = MidiController.fixedTargets + midi.roomTargets(model.rooms)
        let order = ["Faders", "Keys", "Room / Speaker", "Meter"]
        return order.compactMap { g in
            let items = all.filter { $0.group == g }
            return items.isEmpty ? nil : TargetGroup(title: g, targets: items)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                controllerSection
                ForEach(groups) { group in
                    mappingSection(title: group.title, targets: group.targets)
                }
                streamDeckHint
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Remove all MIDI assignments?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Remove All", role: .destructive) { midi.clearAll() }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("CONTROL").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("MIDI Control").font(.largeTitle.weight(.bold))
            }
            Spacer()
            Button("Remove All Assignments…") { confirmClear = true }
                .disabled(midi.bindings.isEmpty)
        }
    }

    // MARK: Controller

    private var controllerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Controller").font(.headline)
            if !midi.available {
                Label("MIDI could not be started on this Mac.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 12) {
                Picker("Input", selection: $midi.selection) {
                    Text("Off").tag("off")
                    Text("All MIDI Inputs").tag("all")
                    if !midi.sources.isEmpty { Divider() }
                    ForEach(midi.sources) { Text($0.name.isEmpty ? "Unnamed Input" : $0.name).tag($0.id) }
                    if midi.selection.hasPrefix("uid:"), !midi.sources.contains(where: { $0.id == midi.selection }) {
                        Text("Disconnected Controller").tag(midi.selection)
                    }
                }
                .frame(width: 340)
                Button { midi.refreshSources(reconnect: true) } label: { Image(systemName: "arrow.clockwise") }
                    .help("Rescan MIDI inputs")
                Text(statusText).foregroundStyle(.secondary).font(.callout)
            }
            HStack(spacing: 6) {
                Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(.secondary)
                Text("Last message:").foregroundStyle(.secondary)
                Text(midi.lastMessage).monospacedDigit()
            }
            .font(.callout)
            Text("Other apps can also send directly to Velar Core's virtual port “Velar Core In” (active unless MIDI is Off).")
                .font(.caption).foregroundStyle(.secondary)

            Divider().padding(.vertical, 4)

            Text("Feedback").font(.headline)
            HStack(spacing: 12) {
                Picker("Send to", selection: $midi.feedbackSelection) {
                    Text("Off").tag("off")
                    Text("Velar Core Out (virtual port)").tag("virtual")
                    if !midi.destinations.isEmpty { Divider() }
                    ForEach(midi.destinations) { Text($0.name.isEmpty ? "Unnamed Output" : $0.name).tag($0.id) }
                    if midi.feedbackSelection.hasPrefix("uid:"), !midi.destinations.contains(where: { $0.id == midi.feedbackSelection }) {
                        Text("Disconnected Output").tag(midi.feedbackSelection)
                    }
                }
                .frame(width: 340)
                Button("Send Current State") { midi.syncFeedback(force: true) }
                    .disabled(midi.feedbackSelection == "off" || !midi.feedbackAvailable)
            }
            Text("Sends the state of every assigned function back to the controller – for key LEDs, Stream Deck key states, LED rings or motor faders. Keys: 127 = on, 0 = off. Faders: position 0–127. Room / Speaker keys: 127 for the active one.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let warning = loopWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
    }

    /// Feedback and input on the same bus can loop. Echoes are filtered, but a separate path is cleaner.
    private var loopWarning: String? {
        guard midi.feedbackSelection.hasPrefix("uid:"),
              let dest = midi.destinations.first(where: { $0.id == midi.feedbackSelection }) else { return nil }
        let listensToSame: Bool
        switch midi.selection {
        case "off": listensToSame = false
        case "all": listensToSame = midi.sources.contains { $0.name == dest.name }
        default:    listensToSame = midi.sources.first { $0.id == midi.selection }?.name == dest.name
        }
        guard listensToSame, dest.name.localizedCaseInsensitiveContains("IAC") else { return nil }
        return "Feedback goes to the same IAC bus Velar Core listens on. Echoes are filtered, but for a clean setup use “Velar Core Out” or a second IAC bus for feedback."
    }

    private var statusText: String {
        switch midi.selection {
        case "off": return "MIDI control is off"
        default:
            return midi.connectedCount == 0 ? "No input connected"
                 : midi.connectedCount == 1 ? "1 input connected" : "\(midi.connectedCount) inputs connected"
        }
    }

    // MARK: Mapping

    private func mappingSection(title: String, targets: [MidiTarget]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            VStack(spacing: 0) {
                ForEach(targets) { target in
                    MidiMappingRow(target: target)
                    if target.id != targets.last?.id { Divider() }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
        }
    }

    // MARK: Hint

    private var streamDeckHint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Using an Elgato Stream Deck", systemImage: "square.grid.3x3.fill").font(.headline)
            Text("""
            1. Install a MIDI plugin from the Stream Deck Marketplace (search for “MIDI”).
            2. In the plugin, choose “Velar Core In” as MIDI output – a Note On/Off or CC per key, CC for dials.
            3. For key states, choose “Velar Core Out” as MIDI input in the plugin and set Feedback above to “Velar Core Out”.
            4. Click Learn next to a function here and press the Stream Deck key.
            No virtual ports in your plugin? Use the IAC Driver instead (Audio MIDI Setup › Window › Show MIDI Studio › IAC Driver › “Device is online”).
            Stream Deck+ dials send relative values: set the fader mode to “Relative”.
            """)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct MidiMappingRow: View {
    @ObservedObject private var midi = MidiController.shared
    let target: MidiTarget

    private var binding: MidiBinding? { midi.bindings[target.id] }
    private var isLearning: Bool { midi.learning == target.id }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
            Text(target.title).frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if isLearning {
                    Text("Move or press a control…").foregroundStyle(Color.accentColor)
                } else if let b = binding {
                    Text(b.label).monospacedDigit()
                } else {
                    Text("Not assigned").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 190, alignment: .leading)

            modePicker.frame(width: 150)

            Button(isLearning ? "Cancel" : "Learn") { midi.toggleLearn(target.id) }
                .frame(width: 70)
            Button { midi.clear(target.id) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(binding == nil)
                .help("Remove assignment")
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(isLearning ? Color.accentColor.opacity(0.08) : Color.clear)
    }

    @ViewBuilder private var modePicker: some View {
        switch target.kind {
        case .continuous:
            Picker("", selection: Binding(get: { binding?.faderMode ?? .absolute },
                                          set: { midi.setFaderMode($0, for: target.id) })) {
                Text("Absolute").tag(MidiBinding.FaderMode.absolute)
                Text("Relative").tag(MidiBinding.FaderMode.relative)
            }
            .labelsHidden()
            .disabled(binding == nil)
            .help("Absolute: faders/knobs 0–127. Relative: endless encoders (e.g. Stream Deck+ dials).")
        case .toggle:
            Picker("", selection: Binding(get: { binding?.buttonMode ?? .toggle },
                                          set: { midi.setButtonMode($0, for: target.id) })) {
                Text("Toggle on press").tag(MidiBinding.ButtonMode.toggle)
                Text("Follow value").tag(MidiBinding.ButtonMode.follow)
            }
            .labelsHidden()
            .disabled(binding == nil)
            .help("Toggle on press: every press switches. Follow value: on while value ≥ 64 / Note On.")
        case .trigger:
            Text("on press").foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var icon: String {
        switch target.kind {
        case .continuous: return "slider.vertical.3"
        case .toggle: return "power"
        case .trigger: return "hand.tap"
        }
    }
}
