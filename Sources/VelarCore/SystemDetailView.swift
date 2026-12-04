// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI
import CEngine

/// Settings › Systems: a speaker system made of several speakers, each routed to any output
/// channel of any connected device, with crossover, own correction filter, gain, delay, polarity.
struct SystemDetailView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = RoomSettingsStore.shared
    let systemID: UUID
    @State private var templateToApply: SystemTemplate?
    @State private var speakerToDelete: UUID?

    private var system: SpeakerSystem? { model.systems.first { $0.id == systemID } }
    private var isActive: Bool { model.activeSystemID == systemID }

    static let palette: [Color] = [.orange, .teal, .pink, .blue, .green, .purple, .yellow, .cyan,
                                   .mint, .indigo, .red, .brown, .orange, .teal, .pink, .blue]

    /// Name of a Room / Speaker entry with its correction type, e.g. “Living Room · EQ”
    static func entryTitle(_ name: String) -> String {
        "\(name) · \(RoomSettingsStore.shared.settings(for: name).correction.short)"
    }

    var body: some View {
        if let sys = system {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(sys)
                    banners(sys)
                    correctionSection(sys)
                    GroupBox {
                        CrossoverPlot(system: sys, sampleRate: model.currentRate > 0 ? model.currentRate : 48000)
                            .frame(height: 230)
                            .padding(6)
                    } label: {
                        Text("Crossover response (without correction filters)").font(.headline)
                    }
                    if sys.speakers.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "hifispeaker.2").font(.system(size: 30)).foregroundStyle(.secondary)
                            Text("No speakers yet – add one or apply a template.").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(30)
                    }
                    ForEach(sys.speakers) { spk in
                        let index = sys.speakers.firstIndex { $0.id == spk.id } ?? 0
                        SpeakerCard(speaker: speakerBinding(spk.id),
                                    perSpeakerCorrection: sys.correctionMode == .perSpeaker,
                                    systemCorrection: sys.globalCorrection,
                                    color: Self.palette[index % Self.palette.count],
                                    isFirst: index == 0, isLast: index == sys.speakers.count - 1,
                                    duplicate: { duplicateSpeaker(spk.id) },
                                    move: { moveSpeaker(spk.id, by: $0) },
                                    delete: { speakerToDelete = spk.id })
                    }
                    Button { addSpeaker() } label: { Label("Add Speaker", systemImage: "plus") }
                        .disabled(sys.speakers.count >= Int(VC_MAX_SPEAKERS))
                }
                .padding(20)
            }
            .confirmationDialog("Replace all speakers of “\(sys.name)” with the template “\(templateToApply?.rawValue ?? "")”?",
                                isPresented: Binding(get: { templateToApply != nil }, set: { if !$0 { templateToApply = nil } }),
                                titleVisibility: .visible) {
                Button("Replace Speakers", role: .destructive) {
                    if let t = templateToApply { update { $0.speakers = t.speakers(device: defaultDevice) } }
                    templateToApply = nil
                }
                Button("Cancel", role: .cancel) { templateToApply = nil }
            }
            .confirmationDialog("Remove this speaker?",
                                isPresented: Binding(get: { speakerToDelete != nil }, set: { if !$0 { speakerToDelete = nil } }),
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    if let id = speakerToDelete { update { $0.speakers.removeAll { $0.id == id } } }
                    speakerToDelete = nil
                }
                Button("Cancel", role: .cancel) { speakerToDelete = nil }
            }
        } else {
            Text("This system no longer exists.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Header

    private func header(_ sys: SpeakerSystem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: isActive ? "hifispeaker.2.fill" : "hifispeaker.2")
                .font(.system(size: 22))
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
            CommitTextField(title: "System name", text: Binding(get: { system?.name ?? "" },
                                                                set: { n in update { $0.name = n } }))
                .textFieldStyle(.plain)
                .font(.title.weight(.semibold))
                .frame(maxWidth: 380)
            Spacer()
            Menu {
                ForEach(SystemTemplate.allCases.filter { $0 != .empty }) { t in
                    Button(t.rawValue) { templateToApply = t }
                }
            } label: { Label("Template", systemImage: "square.grid.2x2") }
            .fixedSize()
            if isActive {
                Label("Active", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Use Stereo Instead") { model.activeSystemID = nil }
            } else {
                Button("Use This System") { model.activeSystemID = systemID }
                    .buttonStyle(.borderedProminent)
                    .disabled(sys.speakers.isEmpty)
            }
        }
    }

    private func correctionSection(_ sys: SpeakerSystem) -> some View {
        GroupBox {
            HStack(spacing: 12) {
                Picker("", selection: Binding(get: { system?.correctionMode ?? .perSpeaker },
                                              set: { m in update { $0.correctionMode = m } })) {
                    ForEach(SystemCorrectionMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
                if sys.correctionMode == .wholeSystem {
                    Picker("", selection: Binding(get: { system?.globalCorrection ?? "" },
                                                  set: { v in update { $0.globalCorrection = v.isEmpty ? nil : v } })) {
                        Text("None").tag("")
                        if let c = sys.globalCorrection, !model.rooms.contains(where: { $0.name == c }) {
                            Text("\(c) (missing)").tag(c)
                        }
                        ForEach(model.rooms) { Text(SystemDetailView.entryTitle($0.name)).tag($0.name) }
                    }
                    .labelsHidden()
                    .frame(width: 240)
                    Text("Left / right correction of this Room / Speaker – convolution or equalizer, as set there – "
                         + "applied to the whole system before the crossover.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Every speaker gets its own correction – choose it in each speaker below. "
                         + "Each Room / Speaker entry is either a convolution (WAV) or an equalizer.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(6)
        } label: {
            Text("Correction (convolution or equalizer)").font(.headline)
        }
    }

    @ViewBuilder
    private func banners(_ sys: SpeakerSystem) -> some View {
        if isActive {
            ForEach(model.systemWarnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if let e = model.filterError {
                Label(e, systemImage: "exclamationmark.octagon.fill").foregroundStyle(.red)
            }
        }
        Label("Set the crossover before turning up: tweeters always need a high-pass. The crossover stays active with BYPASS. "
              + "Several devices are combined automatically (first device = clock, the others with drift correction).",
              systemImage: "info.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    // MARK: Editing

    private var defaultDevice: String {
        system?.speakers.last?.deviceUID ?? model.outputDevices.first { $0.uid == model.outputUID }?.uid
            ?? model.outputDevices.first?.uid ?? ""
    }

    private func update(_ change: (inout SpeakerSystem) -> Void) {
        guard let i = model.systems.firstIndex(where: { $0.id == systemID }) else { return }
        var all = model.systems
        change(&all[i])
        model.systems = all
    }

    private func speakerBinding(_ sid: UUID) -> Binding<SpeakerConfig> {
        Binding(
            get: { system?.speakers.first { $0.id == sid } ?? SpeakerConfig(name: "") },
            set: { new in
                update { sys in
                    if let i = sys.speakers.firstIndex(where: { $0.id == sid }) { sys.speakers[i] = new }
                }
            })
    }

    private func addSpeaker() {
        let dev = defaultDevice
        let used = Set(system?.speakers.filter { $0.deviceUID == dev }.map(\.channel) ?? [])
        let maxCh = model.device(uid: dev)?.outputs ?? 2
        let ch = (1...max(maxCh, 1)).first { !used.contains($0) } ?? 1
        let n = (system?.speakers.count ?? 0) + 1
        update { $0.speakers.append(SpeakerConfig(name: "Speaker \(n)", deviceUID: dev, channel: ch,
                                                  source: ch % 2 == 1 ? .left : .right)) }
    }

    private func duplicateSpeaker(_ sid: UUID) {
        update { sys in
            guard let i = sys.speakers.firstIndex(where: { $0.id == sid }), sys.speakers.count < Int(VC_MAX_SPEAKERS) else { return }
            var copy = sys.speakers[i]
            copy.id = UUID()
            copy.name += " copy"
            copy.mute = true                         // safety: a copy starts muted until its output is checked
            sys.speakers.insert(copy, at: i + 1)
        }
    }

    private func moveSpeaker(_ sid: UUID, by delta: Int) {
        update { sys in
            guard let i = sys.speakers.firstIndex(where: { $0.id == sid }) else { return }
            let j = i + delta
            guard j >= 0, j < sys.speakers.count else { return }
            sys.speakers.swapAt(i, j)
        }
    }
}

// MARK: - Speaker card

struct SpeakerCard: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = RoomSettingsStore.shared
    @Binding var speaker: SpeakerConfig
    let perSpeakerCorrection: Bool
    let systemCorrection: String?
    let color: Color
    let isFirst: Bool
    let isLast: Bool
    let duplicate: () -> Void
    let move: (Int) -> Void
    let delete: () -> Void

    private var device: AudioDevice? { model.device(uid: speaker.deviceUID) }
    /// Type of the chosen Room / Speaker entry, e.g. “equalizer: 5 bands”
    private var correctionNote: String? {
        guard let c = speaker.correction, model.rooms.contains(where: { $0.name == c }) else { return nil }
        let rs = store.settings(for: c)
        if rs.correction == .equalizer { return "equalizer: " + rs.eq.summary }
        return "convolution (WAV)"
    }
    private var systemCorrectionTitle: String {
        guard let c = systemCorrection else { return "none" }
        return SystemDetailView.entryTitle(c)
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                // Row 1: name, output, source, switches
                HStack(spacing: 14) {
                    Circle().fill(color).frame(width: 10, height: 10)
                    CommitTextField(title: "Name", text: $speaker.name)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)
                    labeled("Output") {
                        Picker("", selection: $speaker.deviceUID) {
                            if device == nil {
                                Text(speaker.deviceUID.isEmpty ? "Choose…" : "Not connected").tag(speaker.deviceUID)
                            }
                            ForEach(model.outputDevices) { Text($0.name).tag($0.uid) }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                        Picker("", selection: $speaker.channel) {
                            ForEach(1...max(device?.outputs ?? 2, speaker.channel, 1), id: \.self) { ch in
                                Text("Ch \(ch)").tag(ch)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 80)
                    }
                    labeled("Source") {
                        Picker("", selection: $speaker.source) {
                            ForEach(SpeakerSource.allCases) { Text($0.short).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 140)
                    }
                    Spacer()
                    Toggle("Invert", isOn: $speaker.invert).help("Reverse polarity (180°)").fixedSize()
                    Toggle("Mute", isOn: $speaker.mute).fixedSize()
                    Menu {
                        Button("Duplicate") { duplicate() }
                        Button("Move Up") { move(-1) }.disabled(isFirst)
                        Button("Move Down") { move(1) }.disabled(isLast)
                        Divider()
                        Button("Remove…", role: .destructive) { delete() }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                // Row 2: crossover
                HStack(spacing: 14) {
                    Color.clear.frame(width: 10, height: 1)
                    labeled("High-pass") {
                        Picker("", selection: $speaker.hpType) {
                            ForEach(CrossoverType.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 200)
                        FrequencyField(hz: $speaker.hpHz).disabled(speaker.hpType == .off)
                    }
                    labeled("Low-pass") {
                        Picker("", selection: $speaker.lpType) {
                            ForEach(CrossoverType.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 200)
                        FrequencyField(hz: $speaker.lpHz).disabled(speaker.lpType == .off)
                    }
                    if speaker.hpType == .lr12 || speaker.lpType == .lr12 {
                        Text("LR 12: invert one way").font(.caption).foregroundStyle(.secondary).fixedSize()
                            .help("With Linkwitz-Riley 12 dB/oct the two ways only sum flat when one of them is inverted.")
                    }
                    Spacer()
                }

                // Row 3: correction
                HStack(spacing: 14) {
                    Color.clear.frame(width: 10, height: 1)
                    if !perSpeakerCorrection {
                        labeled("Correction") {
                            Text("whole system – \(systemCorrectionTitle)")
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    } else {
                        labeled("Correction") {
                            Picker("", selection: Binding(get: { speaker.correction ?? "" },
                                                          set: { speaker.correction = $0.isEmpty ? nil : $0 })) {
                                Text("None").tag("")
                                if let c = speaker.correction, !model.rooms.contains(where: { $0.name == c }) {
                                    Text("\(c) (missing)").tag(c)
                                }
                                ForEach(model.rooms) { Text(SystemDetailView.entryTitle($0.name)).tag($0.name) }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                            Picker("", selection: $speaker.correctionSide) {
                                ForEach(CorrectionSide.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 150)
                            .disabled(speaker.correction == nil)
                            if let note = correctionNote {
                                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize()
                            }
                        }
                    }
                    Spacer()
                }

                // Row 4: gain, delay
                HStack(spacing: 14) {
                    Color.clear.frame(width: 10, height: 1)
                    labeled("Gain") {
                        Slider(value: $speaker.gainDb, in: -30...12, step: 0.5).frame(width: 140)
                        Text(String(format: "%+.1f dB", speaker.gainDb)).monospacedDigit().frame(width: 62, alignment: .trailing)
                    }
                    labeled("Delay") {
                        TextField("", value: $speaker.delayMs, format: .number.precision(.fractionLength(2)))
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                            .onSubmit { speaker.delayMs = min(max(speaker.delayMs, 0), 100) }
                        Stepper("", value: $speaker.delayMs, in: 0...100, step: 0.05).labelsHidden()
                        Text(String(format: "ms ≙ %.1f cm", speaker.delayMs * 34.3))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                    Spacer()
                }
            }
            .padding(6)
        }
        .opacity(speaker.mute ? 0.6 : 1)
    }

    @ViewBuilder
    private func labeled<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary).fixedSize()
            content()
        }
    }
}

/// Frequency input (Hz) with a stepper in 1/12-octave steps.
struct FrequencyField: View {
    @Binding var hz: Double

    var body: some View {
        HStack(spacing: 2) {
            TextField("", value: $hz, format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 70)
                .onSubmit { hz = min(max(hz, 10), 20000) }
            Text("Hz").foregroundStyle(.secondary)
            Stepper("", onIncrement: { hz = min(20000, (hz * pow(2, 1.0 / 12)).rounded()) },
                        onDecrement: { hz = max(10, (hz / pow(2, 1.0 / 12)).rounded()) })
                .labelsHidden()
        }
    }
}

// MARK: - Crossover response plot

/// Magnitude of every speaker's crossover (with gain, delay, polarity) and the acoustic sum of all
/// speakers that play the left resp. right channel (mono speakers count for both) – for a mono signal.
struct CrossoverPlot: View {
    let system: SpeakerSystem
    let sampleRate: Double

    private let fMin = 20.0, fMax = 20000.0, dbTop = 12.0, dbBottom = -48.0
    private let points = 240

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Canvas { ctx, size in
                let left: CGFloat = 36, bottom = size.height - 18
                let w = size.width - left - 8, h = bottom - 6
                func x(_ f: Double) -> CGFloat { left + w * CGFloat(log(f / fMin) / log(fMax / fMin)) }
                // nicht am unteren Rand festhalten: Kurven fallen nach der Trennfrequenz weiter und verlassen das Bild unten
                func y(_ db: Double) -> CGFloat { 6 + h * CGFloat((dbTop - min(max(db, -400), 100)) / (dbTop - dbBottom)) }
                let plotRect = CGRect(x: left, y: 6, width: w, height: h)

                // grid
                var grid = Path()
                for f in [20.0, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000] {
                    grid.move(to: CGPoint(x: x(f), y: 6)); grid.addLine(to: CGPoint(x: x(f), y: bottom))
                    let label = f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
                    ctx.draw(Text(label).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: x(f), y: bottom + 9))
                }
                for db in stride(from: dbTop, through: dbBottom, by: -6) {
                    grid.move(to: CGPoint(x: left, y: y(db))); grid.addLine(to: CGPoint(x: left + w, y: y(db)))
                    if Int(db) % 12 == 0 {
                        ctx.draw(Text(db == 0 ? "0" : String(format: "%+.0f", db)).font(.caption2).foregroundColor(.secondary),
                                 at: CGPoint(x: left - 16, y: y(db)))
                    }
                }
                ctx.stroke(grid, with: .color(.secondary.opacity(0.18)), lineWidth: 0.5)
                var zero = Path(); zero.move(to: CGPoint(x: left, y: y(0))); zero.addLine(to: CGPoint(x: left + w, y: y(0)))
                ctx.stroke(zero, with: .color(.secondary.opacity(0.5)), lineWidth: 0.8)

                // per speaker + sums (auf die Zeichenfläche beschnitten)
                ctx.clip(to: Path(plotRect))
                let freqs = (0..<points).map { fMin * pow(fMax / fMin, Double($0) / Double(points - 1)) }
                var sumL = Array(repeating: CrossoverMath.Complex(re: 0, im: 0), count: points)
                var sumR = sumL
                var hasL = false, hasR = false
                for (k, s) in system.speakers.enumerated() {
                    var p = Path()
                    for (i, f) in freqs.enumerated() {
                        let r = CrossoverMath.response(s, at: f, sampleRate: sampleRate)
                        if s.source != .right { sumL[i].re += r.re; sumL[i].im += r.im; hasL = true }
                        if s.source != .left { sumR[i].re += r.re; sumR[i].im += r.im; hasR = true }
                        let pt = CGPoint(x: x(f), y: y(CrossoverMath.db(r)))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                    let c = SystemDetailView.palette[k % SystemDetailView.palette.count]
                    ctx.stroke(p, with: .color(c.opacity(s.mute ? 0.3 : 0.9)), lineWidth: 1.5)
                }
                func sumPath(_ v: [CrossoverMath.Complex]) -> Path {
                    var p = Path()
                    for (i, f) in freqs.enumerated() {
                        let pt = CGPoint(x: x(f), y: y(CrossoverMath.db(v[i])))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                    return p
                }
                if hasL { ctx.stroke(sumPath(sumL), with: .color(.primary), lineWidth: 2) }
                if hasR { ctx.stroke(sumPath(sumR), with: .color(.primary.opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
            }
            HStack(spacing: 14) {
                ForEach(system.speakers) { s in
                    let k = system.speakers.firstIndex { $0.id == s.id } ?? 0
                    HStack(spacing: 4) {
                        Circle().fill(SystemDetailView.palette[k % SystemDetailView.palette.count]).frame(width: 8, height: 8)
                        Text(s.name).font(.caption)
                    }
                }
                Spacer()
                HStack(spacing: 4) { Rectangle().fill(Color.primary).frame(width: 16, height: 2); Text("Sum left").font(.caption) }
                HStack(spacing: 4) { Rectangle().fill(Color.primary.opacity(0.7)).frame(width: 16, height: 1.5); Text("Sum right (dashed)").font(.caption) }
            }
        }
    }
}

// MARK: - Text field that commits on Return / leaving the field

/// Writes to the model only when editing ends (Return or leaving the field). Typing a name
/// therefore no longer redraws every window on each keystroke.
struct CommitTextField: View {
    let title: String
    @Binding var text: String
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $draft)
            .focused($focused)
            .onAppear { draft = text }
            .onChange(of: text) { new in if !focused { draft = new } }
            .onChange(of: focused) { isFocused in if !isFocused { commit() } }
            .onSubmit { commit() }
            .onDisappear { commit() }
    }

    private func commit() {
        if draft != text { text = draft }
    }
}
