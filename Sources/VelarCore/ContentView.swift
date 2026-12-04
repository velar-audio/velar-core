// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI

/// Settings window: rooms / speakers, devices, level, filter slopes.
struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?
    @State private var roomToDelete: Room?
    @State private var roomToRename: Room?
    @State private var renameText = ""
    @State private var systemToDelete: SpeakerSystem?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Rooms / Speakers") {
                    ForEach(model.rooms) { room in
                        RoomRow(room: room, isActive: !model.isSystemMode && room.name == model.activeRoomName)
                            .tag(room.name)
                            .contextMenu {
                                Button("Use This Room / Speaker") { model.selectRoom(room.name) }
                                Button("Rename…") { beginRename(room) }
                                Button("Show in Finder") { model.reveal(room.url) }
                                Divider()
                                Button("Move to Trash…", role: .destructive) { roomToDelete = room }
                            }
                    }
                }
                Section("Speaker Systems") {
                    ForEach(model.systems) { sys in
                        SystemRow(system: sys, isActive: model.isSystemMode && model.activeSystemID == sys.id)
                            .tag(ContentView.systemTag(sys.id))
                            .contextMenu {
                                Button("Use This System") { model.activeSystemID = sys.id }
                                    .disabled(sys.speakers.isEmpty)
                                if model.activeSystemID == sys.id {
                                    Button("Use Stereo Instead") { model.activeSystemID = nil }
                                }
                                Button("Duplicate") { duplicateSystem(sys) }
                                Divider()
                                Button("Delete…", role: .destructive) { systemToDelete = sys }
                            }
                    }
                }
                Section("Control") {
                    Label("MIDI Control", systemImage: "pianokeys")
                        .tag(ContentView.midiTag)
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        if let name = model.addRoom() {
                            selection = name
                            if let room = model.rooms.first(where: { $0.name == name }) { beginRename(room) }
                        }
                    } label: { Label("New Room / Speaker", systemImage: "plus") }
                    .buttonStyle(.borderless)
                    .fixedSize()
                    Menu {
                        ForEach(SystemTemplate.allCases) { t in
                            Button(t.rawValue) { createSystem(t) }
                        }
                    } label: { Label("New System", systemImage: "hifispeaker.2") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Create a speaker system with several speakers, crossover and routing")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .navigationSplitViewColumnWidth(min: 280, ideal: 300, max: 380)
        } detail: {
            VStack(spacing: 0) {
                ControlPanel()
                Divider()
                if selection == ContentView.midiTag {
                    MidiSettingsView()
                } else if let id = ContentView.systemID(from: selection) {
                    SystemDetailView(systemID: id)
                        .id(id)
                } else if let name = selection, let room = model.rooms.first(where: { $0.name == name }) {
                    RoomDetailView(room: room, onRename: { beginRename(room) })
                        .id(room.name)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "hifispeaker.2").font(.system(size: 36)).foregroundStyle(.secondary)
                        Text("Select a room / speaker on the left or create a new one.").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationSplitViewColumnWidth(min: 1100, ideal: 1200)
        }
        .toolbar {
            // oben rechts: Info (über den Entwickler, Instagram, Lizenz) und Ko-fi
            ToolbarItemGroup(placement: .primaryAction) {
                AboutButton()
                KofiButton()
            }
        }
        .onDisappear { MeterModel.shared.setConsumer("prefs", active: false) }
        .onAppear {
            MeterModel.shared.setConsumer("prefs", active: true)
            if selection == nil {
                selection = model.isSystemMode ? model.activeSystemID.map(ContentView.systemTag) : model.activeRoomName
            }
        }
        .confirmationDialog("Delete the speaker system “\(systemToDelete?.name ?? "")”?",
                            isPresented: Binding(get: { systemToDelete != nil }, set: { if !$0 { systemToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let sys = systemToDelete {
                    if ContentView.systemID(from: selection) == sys.id { selection = nil }
                    model.systems.removeAll { $0.id == sys.id }
                }
                systemToDelete = nil
            }
            Button("Cancel", role: .cancel) { systemToDelete = nil }
        } message: {
            Text("Routing and crossover settings of this system are removed. Room / Speaker filters are not affected.")
        }
        // Rename
        .alert("Rename Room / Speaker",
               isPresented: Binding(get: { roomToRename != nil }, set: { if !$0 { roomToRename = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { commitRename() }
            Button("Cancel", role: .cancel) { roomToRename = nil }
        } message: {
            Text("Enter a new name for “\(roomToRename?.name ?? "")”. The filter files stay where they are.")
        }
        // Delete
        .confirmationDialog("Move “\(roomToDelete?.name ?? "")” to the Trash?",
                            isPresented: Binding(get: { roomToDelete != nil }, set: { if !$0 { roomToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                if let r = roomToDelete {
                    if selection == r.name { selection = nil }
                    model.trashRoom(r)
                }
                roomToDelete = nil
            }
            Button("Cancel", role: .cancel) { roomToDelete = nil }
        } message: {
            Text("The folder and all of its filter files will be moved to the Trash and can be restored from there.")
        }
    }

    static let midiTag = "__midi__"

    static func systemTag(_ id: UUID) -> String { "__sys__:" + id.uuidString }
    static func systemID(from tag: String?) -> UUID? {
        guard let t = tag, t.hasPrefix("__sys__:") else { return nil }
        return UUID(uuidString: String(t.dropFirst(8)))
    }

    private func createSystem(_ template: SystemTemplate) {
        let dev = model.outputDevices.first { $0.uid == model.outputUID }?.uid ?? model.outputDevices.first?.uid ?? ""
        var n = model.systems.count + 1
        var name = "System \(n)"
        while model.systems.contains(where: { $0.name == name }) { n += 1; name = "System \(n)" }
        let sys = SpeakerSystem(name: name, speakers: template.speakers(device: dev))
        model.systems.append(sys)
        selection = ContentView.systemTag(sys.id)
    }

    private func duplicateSystem(_ sys: SpeakerSystem) {
        var copy = sys
        copy.id = UUID()
        copy.name = sys.name + " copy"
        copy.speakers = sys.speakers.map { var s = $0; s.id = UUID(); return s }
        model.systems.append(copy)
        selection = ContentView.systemTag(copy.id)
    }

    private func beginRename(_ room: Room) {
        renameText = room.name
        roomToRename = room
    }

    private func commitRename() {
        guard let room = roomToRename else { return }
        if let newName = model.renameRoom(room, to: renameText), selection == room.name {
            selection = newName
        }
        roomToRename = nil
    }
}

struct SystemRow: View {
    let system: SpeakerSystem
    let isActive: Bool

    var body: some View {
        HStack {
            Image(systemName: isActive ? "hifispeaker.2.fill" : "hifispeaker.2")
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            Text(system.name)
            Spacer()
            Text("\(system.speakers.count) spk").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct RoomRow: View {
    let room: Room
    let isActive: Bool
    @ObservedObject private var store = RoomSettingsStore.shared

    var body: some View {
        HStack {
            Image(systemName: isActive ? "speaker.wave.2.fill" : "hifispeaker")
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            Text(room.name)
            Spacer()
            if store.settings(for: room.name).correction == .equalizer {
                Label("EQ", systemImage: "slider.vertical.3")
                    .labelStyle(.titleAndIcon)
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Equalizer")
            } else {
                let rates = Set(room.files.map(\.sampleRate)).count
                if rates > 0 {
                    Text("\(rates) \(rates == 1 ? "rate" : "rates")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Top control panel

struct ControlPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            presetSection
            generalSection
            MeterInfoLine()
            banners
        }
        .padding(16)
        .background(.bar)
    }

    // MARK: Header – which Room / Speaker or system is active

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.isSystemMode ? "SPEAKER SYSTEM" : "ROOM / SPEAKER")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(model.presetName.isEmpty ? "–" : model.presetName)
                        .font(.system(size: 30, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(typeBadge)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .foregroundStyle(Color.accentColor)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .help(typeHelp)
                }
            }
            .layoutPriority(1)
            Picker("", selection: $model.outputSelection) {
                Section("Rooms / Speakers (stereo)") {
                    ForEach(model.rooms) { Text($0.name).tag("room:" + $0.name) }
                }
                if model.systems.contains(where: { !$0.speakers.isEmpty }) {
                    Section("Speaker Systems") {
                        ForEach(model.systems.filter { !$0.speakers.isEmpty }) { Text($0.name).tag("sys:" + $0.id.uuidString) }
                    }
                }
            }
            .labelsHidden()
            .frame(width: 240)
            .help("Switch the room / speaker or speaker system – its saved settings below are loaded with it")
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 4) {
                Toggle(isOn: $model.enabled) {
                    Text("Room Correction").font(.title3.weight(.semibold))
                }
                .toggleStyle(.switch)
                .controlSize(.large)
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(model.statusLine).font(.callout.weight(.semibold))
                }
                Text(model.activeFilterText)
                    .font(.caption).foregroundStyle(model.activeFilterResampled ? Color.orange : Color.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    /// Correction type of the active Room / Speaker (not observing the settings store: dragging an EQ band
    /// must not redraw this panel – the app model republishes when the running type changes)
    private var correctionType: CorrectionType {
        if model.activeCorrection.equalizer { return .equalizer }
        if model.activeCorrection.convolution { return .convolution }
        return RoomSettingsStore.shared.settings(for: model.activeRoomName).correction
    }

    private var typeBadge: String { model.isSystemMode ? "SYSTEM" : correctionType.short }

    private var typeHelp: String {
        if model.isSystemMode { return "Speaker system with crossover" }
        return correctionType == .equalizer ? "Correction: equalizer" : "Correction: convolution (WAV filters)"
    }

    // MARK: Saved with the Room / Speaker or system

    private var latencyHelp: String {
        if model.outputIsBluetooth {
            return "Bluetooth: Velar Core uses at least 512 samples and a larger safety buffer. The Bluetooth link itself "
                + "adds about 150–250 ms, so smaller buffers would only cause dropouts."
        }
        if model.blockSize <= 128 {
            return "Ultra Low / Very Low: best with the equalizer. Convolution still works with 256-sample blocks. "
                + "If dropouts occur, the safety buffer grows by itself until playback is stable."
        }
        return "Equalizer and no filter add no latency; convolution adds one block."
    }

    /// Raten zur Auswahl; die gespeicherte bleibt sichtbar, auch wenn das Gerät gerade fehlt
    private var rateChoices: [Double] {
        var r = model.selectableRates
        let s = model.sampleRateSetting
        if s > 0 && !r.contains(where: { abs($0 - s) < 0.5 }) { r.append(s); r.sort() }
        return r
    }

    private var rateStatus: String {
        var parts: [String] = []
        if model.engineRunning { parts.append("running at \(RateFormat.text(Int(model.currentRate.rounded())))") }
        let r = model.selectableRates
        if model.outputIsBluetooth {
            parts.append(r.count == 1 ? "Bluetooth: only \(RateFormat.text(Int(r[0].rounded())))" : "Bluetooth")
        } else if r.count == 1 {
            parts.append("the device offers only this rate")
        }
        return parts.joined(separator: " · ")
    }

    private var presetSection: some View {
        GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Output").foregroundStyle(.secondary)
                    if model.isSystemMode, let sys = model.activeSystem {
                        HStack {
                            Image(systemName: "hifispeaker.2.fill").foregroundStyle(Color.accentColor)
                            Text("\(sys.speakers.count) speakers on \(sys.deviceUIDs.count) device\(sys.deviceUIDs.count == 1 ? "" : "s")")
                                .lineLimit(1)
                            Spacer()
                            Button("Stereo") { model.activeSystemID = nil }
                                .help("Leave the speaker system and play stereo on the output device")
                        }
                    } else {
                        Picker("", selection: Binding(get: { model.outputUID }, set: { model.selectOutput($0) })) {
                            if model.outputNotConnected {
                                // gespeichertes Gerät fehlt: bleibt gewählt, als „nicht verbunden“ markiert
                                Text("\(model.outputName(model.outputUID)) – not connected").tag(model.outputUID)
                                Divider()
                            }
                            ForEach(model.outputDevices) { Text($0.name).tag($0.uid) }
                        }
                        .labelsHidden()
                    }
                    Text("Level").foregroundStyle(.secondary)
                    HStack {
                        Slider(value: $model.gainDb, in: -24...6, step: 0.5)
                        Text(String(format: "%+.1f dB", model.gainDb)).monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                GridRow {
                    Text("Sample Rate").foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Picker("", selection: $model.sampleRateSetting) {
                            Text("Auto").tag(0.0)
                            Divider()
                            ForEach(rateChoices, id: \.self) { r in
                                Text(RateFormat.text(Int(r.rounded()))).tag(r)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 110)
                        .help("Auto: the rate of the output device – Velar Core follows when a player or Audio MIDI Setup changes it. "
                              + "A fixed rate is set when starting and kept, also if another app changes it. "
                              + "Only rates that the output device and BlackHole both support are listed.")
                        Text(rateStatus).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .gridCellColumns(3)
                }
                if let name = model.waitingForOutput {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Label("\(name) is not connected. Velar Core outputs nothing and connects automatically as soon "
                              + "as it is available – or choose another output.", systemImage: "headphones.circle")
                            .font(.callout).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .gridCellColumns(3)
                    }
                }
                GridRow {
                    Text("Low/High Cut").foregroundStyle(.secondary)
                    HStack {
                        Picker("", selection: $model.cutSlope12) {
                            Text("6 dB/oct").tag(false)
                            Text("12 dB/oct").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 190)
                        Text("Slope").foregroundStyle(.secondary).font(.callout)
                    }
                    Text("Mid Focus").foregroundStyle(.secondary)
                    HStack {
                        Picker("", selection: $model.midSlope12) {
                            Text("6 dB/oct").tag(false)
                            Text("12 dB/oct").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 190)
                        Text("Band-pass 200 Hz – 2 kHz").foregroundStyle(.secondary).font(.callout)
                    }
                }
                GridRow {
                    Text("Mono").foregroundStyle(.secondary)
                    Picker("", selection: $model.monoMode) {
                        ForEach(0..<3) { Text(MonoModeName.titles[$0]).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .help("Dual Mono: both speakers play the sum. True Mono: only the left or right speaker plays the sum.")
                    Text("Keys").foregroundStyle(.secondary)
                    Text(filterSummary)
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                        .help("Low Cut, High Cut, MONO and MID FOCUS are switched in the main window – they are saved with this room / speaker, too.")
                }
            }
            .padding(6)
        } label: {
            Label("Saved with “\(model.presetName)”", systemImage: "square.and.arrow.down.on.square")
                .font(.headline)
                .help("Output, level, low/high cut, mono and mid focus belong to the chosen room / speaker or speaker system "
                      + "and are recalled when you switch. Changes are saved automatically.")
        }
    }

    private var filterSummary: String {
        var parts: [String] = []
        parts.append(model.lowCutOn ? "Low Cut " + FreqFormat.text(model.lowCutHz) : "Low Cut off")
        parts.append(model.highCutOn ? "High Cut " + FreqFormat.text(model.highCutHz) : "High Cut off")
        parts.append(model.mono ? "Mono on" : "Mono off")
        parts.append(model.midFocus ? "Mid Focus on" : "Mid Focus off")
        return parts.joined(separator: " · ")
    }

    // MARK: General – the same for every Room / Speaker

    private var generalSection: some View {
        GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Virtual").foregroundStyle(.secondary)
                    Picker("", selection: Binding(get: { model.inputUID }, set: { model.selectInput($0) })) {
                        ForEach(model.inputDevices) { Text($0.name).tag($0.uid) }
                    }
                    .labelsHidden()
                    Text("Latency").foregroundStyle(.secondary)
                    HStack {
                        Picker("", selection: Binding(get: { model.blockSize }, set: { model.selectBlockSize($0) })) {
                            Text("Ultra Low").tag(64)
                            Text("Very Low").tag(128)
                            Text("Low").tag(256)
                            Text("Normal").tag(512)
                            Text("High").tag(1024)
                            Text("Very High").tag(2048)
                        }
                        .labelsHidden()
                        .frame(width: 110)
                        Text(String(format: model.latencyMs < 10 ? "≈ %.1f ms" : "≈ %.0f ms", model.latencyMs))
                            .foregroundStyle(.secondary).monospacedDigit()
                            .help(latencyHelp)
                    }
                }
                GridRow {
                    Text("Meter").foregroundStyle(.secondary)
                    HStack {
                        Picker("", selection: $model.meterMode) {
                            ForEach(MeterMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 300)
                        if model.meterMode == .lufsI {
                            LoudnessReadout()
                            Button("Reset") { model.resetLoudness() }
                                .help("Start a new integrated loudness measurement")
                        }
                    }
                    Text("Output Peak").foregroundStyle(.secondary)
                    OutputPeakView()
                        .help("Peak after level, correction and filters – warns before the output clips. The main meter measures the input, before any processing.")
                }
                GridRow {
                    Text("Clock Sync").foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Toggle("Compensate clock drift", isOn: $model.clockSync)
                            .toggleStyle(.checkbox)
                            .fixedSize()
                        ClockStatusView(enabled: model.clockSync)
                    }
                    .help("BlackHole runs on the computer's clock, the output device on its own crystal. They differ by a few "
                          + "ppm, so without compensation the buffer slowly runs empty or full and a short gap is heard "
                          + "every 10–60 minutes. The compensation follows the difference with a transparent resampler "
                          + "(error below 0.001 dB in the audible range).")
                    Text("Dropouts").foregroundStyle(.secondary)
                    DropoutView()
                }
                GridRow {
                    Text("Options").foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        Toggle("Route system output automatically", isOn: $model.autoRouteSystemOutput)
                        Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    }
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .gridCellColumns(3)
                }
            }
            .padding(6)
        } label: {
            Label("General – for all rooms / speakers", systemImage: "gearshape")
                .font(.headline)
        }
    }

    private var statusColor: Color {
        if !model.engineRunning { return .red }
        if !model.enabled { return .gray }
        return model.activeFilterRate > 0 ? .green : .orange
    }

    @ViewBuilder private var banners: some View {
        if model.virtualDeviceMissing {
            Banner(icon: "exclamationmark.triangle.fill", color: .red,
                   text: "BlackHole is missing. Install it in Terminal: brew install blackhole-2ch – Velar Core detects it automatically afterwards.")
        }
        if let w = model.warning {
            Banner(icon: "exclamationmark.triangle.fill", color: .orange, text: w)
        }
        if let e = model.filterError {
            Banner(icon: "xmark.octagon.fill", color: .red, text: "The filter could not be loaded: \(e)")
        }
        if model.engineRunning && !model.systemOutputRouted {
            HStack {
                Banner(icon: "arrow.triangle.branch", color: .blue,
                       text: "The system output is currently not routed through Velar Core.")
                Button("Route") { model.routeSystemOutput() }
            }
        }
        ClipBanner()
    }
}

struct Banner: View {
    let icon: String
    let color: Color
    let text: String
    var body: some View {
        Label { Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) }
              icon: { Image(systemName: icon).foregroundStyle(color) }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Output peak of the engine – observes only EngineStats, not the whole app model.
struct OutputPeakView: View {
    @ObservedObject private var stats = EngineStats.shared
    var body: some View { PeakMeter(db: stats.peakDb) }
}

/// Measured clock difference BlackHole ↔ output device
struct ClockStatusView: View {
    @ObservedObject private var stats = EngineStats.shared
    let enabled: Bool

    var body: some View {
        Group {
            if !enabled {
                Text("off – a short gap every 10–60 min is possible")
            } else if stats.clockLocked {
                Text(String(format: "locked · BlackHole %+.1f ppm against the output", stats.clockPpm))
            } else {
                Text("measuring…")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }
}

/// Buffer under-/overruns since the audio engine started
struct DropoutView: View {
    @ObservedObject private var stats = EngineStats.shared

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(stats.dropouts == 0 ? Color.secondary : Color.orange)
            .monospacedDigit()
            .help("Short gaps in the sound (buffer ran empty or full). A few at start or when switching devices are normal.")
    }

    private var text: String { stats.dropouts == 0 ? "none" : "\(stats.dropouts) since start" }
}

struct ClipBanner: View {
    @ObservedObject private var stats = EngineStats.shared
    var body: some View {
        if stats.peakDb > -0.1 {
            Banner(icon: "waveform.badge.exclamationmark", color: .red,
                   text: "Clipping! Lower the level – correction filters often boost frequencies.")
        }
    }
}

struct PeakMeter: View {
    let db: Float
    @State private var held: Float = -60

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { geo in
                let frac = CGFloat(max(0, min(1, (held + 60) / 60)))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.2))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(held > -0.1 ? Color.red : held > -6 ? Color.orange : Color.green)
                        .frame(width: geo.size.width * frac)
                }
            }
            .frame(height: 8)
            Text(held <= -59 ? "–∞ dB" : String(format: "%.1f dB", held))
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
        }
        .onChange(of: db) { new in
            held = new > held ? new : max(new, held - 3)    // fast attack, slow release
        }
    }
}

/// Current integrated loudness, for the settings window.
struct LoudnessReadout: View {
    @ObservedObject private var meter = MeterModel.shared
    var body: some View {
        Text(meter.lufs.isFinite ? String(format: "%.1f LUFS", meter.lufs) : "–– LUFS")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 80, alignment: .trailing)
    }
}

/// Explains where the meter measures and that the BlackHole (system) volume is compensated.
struct MeterInfoLine: View {
    @ObservedObject private var meter = MeterModel.shared

    var body: some View {
        Label {
            Text(text).font(.caption).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: meter.paused ? "pause.circle" : "gauge.with.dots.needle.50percent")
                .foregroundStyle(meter.paused ? Color.orange : Color.secondary)
        }
    }

    private var text: String {
        let base = "Meter measures the incoming signal before any processing"
        if meter.paused { return base + " – paused: BlackHole is muted or at 0 %." }
        guard let db = meter.inputVolumeDb else { return base + "." }
        if abs(db) < 0.05 { return base + " – BlackHole volume at 100 %." }
        return base + String(format: " – as at 100 %% volume (current BlackHole volume %.1f dB is compensated).", db)
    }
}
