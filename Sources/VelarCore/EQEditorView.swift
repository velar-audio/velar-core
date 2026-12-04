// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Settings › Room / Speaker › Equalizer: response curve with draggable band handles, band list,
/// preamp, L/R link and import of REW / Equalizer APO filter lists. Every change is heard at once
/// (the engine glides to the new values, no rebuild).
struct EQEditorView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = RoomSettingsStore.shared
    let roomName: String
    @State private var editRight = false
    @State private var selected: UUID?
    @State private var message: String?

    private var eq: EQSettings { store.settings(for: roomName).eq }
    private var editingRight: Bool { editRight && !eq.linked }
    /// Bands of the side being edited (left, or right when L/R are separate)
    private var bands: [EQBand] { eq.bands(right: editingRight) }
    private var sampleRate: Double { model.currentRate > 0 ? model.currentRate : 48000 }

    static let palette = SystemDetailView.palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            EQTipsView()
            toolbar
            EQPlot(bands: bands,
                   otherSide: eq.linked ? nil : eq.bands(right: !editingRight),
                   preampDb: eq.preampDb,
                   sampleRate: sampleRate,
                   editingRight: editingRight,
                   selected: $selected,
                   change: { id, f, g in changeBand(id) { b in b.freqHz = f; if let g { b.gainDb = g } } },
                   add: { f, g in addBand(freq: f, gain: g) })
                .frame(height: 280)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
            bandList
            HStack(spacing: 12) {
                Button { addBand(freq: nil, gain: 0) } label: { Label("Add Band", systemImage: "plus") }
                    .disabled(bands.count >= EQSettings.maxBands)
                Menu {
                    Button("From File…") { importFromFile() }
                    Button("Paste Filter Text") { importFromClipboard() }
                } label: { Label("Import", systemImage: "square.and.arrow.down") }
                .fixedSize()
                .help("Filter lists from REW (Export › Filter settings as text) or Equalizer APO (config.txt)")
                Button("Remove All Bands", role: .destructive) { setBands([]) }
                    .disabled(bands.isEmpty)
                if let message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Text("Drag a point in the curve to change frequency and gain, double-click the curve to add a band. "
                 + "Up to \(EQSettings.maxBands) bands per channel. The equalizer adds no latency and works at every sample rate.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 14) {
            Toggle("Same EQ for left and right", isOn: Binding(get: { eq.linked }, set: { setLinked($0) }))
                .toggleStyle(.checkbox)
                .fixedSize()
            if !eq.linked {
                Picker("", selection: $editRight) {
                    Text("Edit Left").tag(false)
                    Text("Edit Right").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                Button("Copy to \(editingRight ? "Left" : "Right")") {
                    let copy = bands.map { b -> EQBand in var c = b; c.id = UUID(); return c }
                    update { e in if editingRight { e.left = copy } else { e.right = copy } }
                }
                .help("Replace the other channel's bands with these")
            }
            Spacer()
            HStack(spacing: 6) {
                Text("Preamp").foregroundStyle(.secondary).fixedSize()
                TextField("", value: Binding(get: { eq.preampDb },
                                             set: { v in update { $0.preampDb = AppModel.clampPreamp(v) } }),
                          format: .number.precision(.fractionLength(1)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 56)
                Stepper("", value: Binding(get: { eq.preampDb }, set: { v in update { $0.preampDb = AppModel.clampPreamp(v) } }),
                        in: EQSettings.preampRange, step: 0.5)
                    .labelsHidden()
                Text("dB").foregroundStyle(.secondary)
                Button("Auto") { autoPreamp() }
                    .help("Lower the preamp by the highest boost, so the equalizer cannot clip")
            }
        }
    }

    // MARK: Band list

    private var bandList: some View {
        VStack(spacing: 0) {
            if bands.isEmpty {
                Text("No bands yet – add one, double-click the curve or import a filter list.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(18)
            } else {
                ForEach(Array(bands.enumerated()), id: \.element.id) { index, band in
                    EQBandRow(band: bandBinding(band.id),
                              number: index + 1,
                              color: Self.palette[index % Self.palette.count],
                              selected: selected == band.id,
                              select: { selected = band.id },
                              delete: { removeBand(band.id) })
                    if index < bands.count - 1 { Divider() }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
    }

    // MARK: Editing

    private func update(_ change: (inout EQSettings) -> Void) {
        var s = store.settings(for: roomName)
        change(&s.eq)
        store.update(roomName) { $0 = s }
    }

    private func setBands(_ list: [EQBand]) {
        let right = editingRight
        update { e in if right { e.right = list } else { e.left = list } }
    }

    private func changeBand(_ id: UUID, _ change: (inout EQBand) -> Void) {
        var list = bands
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i])
        list[i] = list[i].clamped()
        setBands(list)
    }

    private func bandBinding(_ id: UUID) -> Binding<EQBand> {
        Binding(get: { bands.first { $0.id == id } ?? EQBand() },
                set: { new in changeBand(id) { $0 = new } })
    }

    private func addBand(freq: Double?, gain: Double) {
        var list = bands
        guard list.count < EQSettings.maxBands else { return }
        // ohne Position: eine Frequenz, an der noch kein Band liegt
        var f = 1000.0
        if let freq {
            f = freq
        } else {
            let candidates: [Double] = [1000, 100, 3000, 300, 50, 8000, 600, 150, 2000, 5000]
            for cand in candidates where !list.contains(where: { abs(log2($0.freqHz / cand)) < 0.4 }) {
                f = cand
                break
            }
        }
        let band = EQBand(type: .peak, freqHz: f.rounded(), gainDb: gain, q: EQBandType.peak.defaultQ).clamped()
        list.append(band)
        list.sort { $0.freqHz < $1.freqHz }
        setBands(list)
        selected = band.id
    }

    private func removeBand(_ id: UUID) {
        setBands(bands.filter { $0.id != id })
        if selected == id { selected = nil }
    }

    private func setLinked(_ linked: Bool) {
        update { e in
            if !linked && e.right.isEmpty {                     // beim Trennen startet rechts mit einer Kopie von links
                e.right = e.left.map { b -> EQBand in var c = b; c.id = UUID(); return c }
            }
            e.linked = linked
        }
        if linked { editRight = false }
    }

    private func autoPreamp() {
        let boost = max(EQMath.maxBoostDb(eq.left, sampleRate: sampleRate),
                        eq.linked ? 0 : EQMath.maxBoostDb(eq.right, sampleRate: sampleRate))
        let pre = -(boost / 0.5).rounded(.up) * 0.5               // auf 0,5 dB aufrunden
        update { $0.preampDb = AppModel.clampPreamp(pre == 0 ? 0 : pre) }
        message = boost > 0.05 ? String(format: "Highest boost %+.1f dB → preamp %.1f dB", boost, pre)
                               : "No boost – preamp 0 dB"
    }

    // MARK: Import

    private func importFromFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText, .text]
        panel.prompt = "Import"
        panel.message = "Choose a filter list exported from REW or an Equalizer APO config file."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { message = "The file could not be read."; return }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        apply(EQImport.parse(text), source: url.lastPathComponent)
    }

    private func importFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else { message = "The clipboard contains no text."; return }
        apply(EQImport.parse(text), source: "clipboard")
    }

    private func apply(_ r: EQImport.Result, source: String) {
        guard r.total > 0 else {
            message = "No usable filters found in the \(source)" + (r.skipped > 0 ? " (\(r.skipped) skipped)." : ".")
            return
        }
        let right = editingRight
        update { e in
            if r.separateChannels {
                e.linked = false
                e.left = r.left
                e.right = r.right
            } else if right {
                e.right = r.left
            } else {
                e.left = r.left
            }
            if let p = r.preampDb { e.preampDb = AppModel.clampPreamp(p) }
        }
        if r.separateChannels { editRight = false }
        selected = nil
        var text = "Imported \(r.total) band\(r.total == 1 ? "" : "s") from the \(source)"
        if r.separateChannels { text += " (left and right)" }
        if r.skipped > 0 { text += " – \(r.skipped) skipped (unsupported type or more than \(EQSettings.maxBands))" }
        message = text
    }
}

extension AppModel {
    static func clampPreamp(_ v: Double) -> Double {
        min(max(v.isFinite ? v : 0, EQSettings.preampRange.lowerBound), EQSettings.preampRange.upperBound)
    }
}

// MARK: - One band

struct EQBandRow: View {
    @Binding var band: EQBand
    let number: Int
    let color: Color
    let selected: Bool
    let select: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(color.opacity(band.enabled ? 1 : 0.35)).frame(width: 18, height: 18)
                Text("\(number)").font(.caption2.weight(.bold)).foregroundStyle(.black.opacity(0.75))
            }
            .onTapGesture { select() }
            .help("Highlight this band in the curve")
            Toggle("", isOn: $band.enabled).labelsHidden().toggleStyle(.checkbox)
                .help("Band on / off")
            Picker("", selection: Binding(get: { band.type }, set: { setType($0) })) {
                ForEach(EQBandType.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 150)
            FrequencyField(hz: $band.freqHz)
            HStack(spacing: 6) {
                Text("Gain").foregroundStyle(.secondary).fixedSize()
                Slider(value: $band.gainDb, in: EQBand.gainRange)
                    .frame(width: 150)
                TextField("", value: $band.gainDb, format: .number.precision(.fractionLength(1)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 54)
                Text("dB").foregroundStyle(.secondary)
            }
            .disabled(!band.type.hasGain)
            .opacity(band.type.hasGain ? 1 : 0.4)
            HStack(spacing: 4) {
                Text("Q").foregroundStyle(.secondary).fixedSize()
                TextField("", value: $band.q, format: .number.precision(.fractionLength(2)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 54)
                Stepper("", onIncrement: { band.q = min(EQBand.qRange.upperBound, band.q * pow(2, 1.0 / 6)) },
                            onDecrement: { band.q = max(EQBand.qRange.lowerBound, band.q / pow(2, 1.0 / 6)) })
                    .labelsHidden()
                if let ring = ringTime {
                    Label(ringText(ring), systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                        .foregroundStyle(ringIsCritical ? Color.orange : Color.secondary)
                        .monospacedDigit()
                        .fixedSize()
                        .help(ringHelp(ring))
                } else {
                    Text(bandwidthText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        .frame(width: 64, alignment: .leading)
                }
            }
            Spacer()
            Button(action: delete) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Remove this band")
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(selected ? Color.accentColor.opacity(0.10) : Color.clear)
        .opacity(band.enabled ? 1 : 0.6)
    }

    /// Bell / notch: bandwidth in octaves; shelves and pass filters: slope description
    private var bandwidthText: String {
        switch band.type {
        case .peak, .notch:
            let q = max(band.q, 0.01)
            let bw = 2 / log(2) * asinh(1 / (2 * q))          // Q → Bandbreite in Oktaven
            return String(format: "%.2f oct", bw)
        case .highPass, .lowPass:
            return abs(band.q - 0.707) < 0.01 ? "Butterworth" : (band.q > 0.707 ? "resonant" : "soft")
        case .lowShelf, .highShelf:
            return band.q > 0.75 ? "overshoot" : "smooth"
        }
    }

    /// Q above 4: time the filter needs to fade by 60 dB after a sound stops (ringing). nil = Q ≤ 4
    private var ringTime: Double? {
        guard band.q > 4 else { return nil }
        let poleQ = band.type == .peak ? band.q * pow(10, band.gainDb / 40) : band.q   // Glocke: Pol-Güte = Q·√(Verstärkung)
        return 6.91 * poleQ / (Double.pi * max(band.freqHz, 1))
    }

    /// Boosts, shelves and resonant pass filters ring audibly; a narrow cut of a measured room mode is fine
    private var ringIsCritical: Bool {
        switch band.type {
        case .peak: return band.gainDb > 0
        case .notch: return false
        default: return true
        }
    }

    private func ringText(_ t: Double) -> String {
        t >= 1 ? String(format: "rings %.1f s", t) : String(format: "rings %.0f ms", t * 1000)
    }

    private func ringHelp(_ t: Double) -> String {
        let time = t >= 1 ? String(format: "%.1f s", t) : String(format: "%.0f ms", t * 1000)
        let advice = ringIsCritical
            ? "Avoid this for boosts – lower Q (≤ 4) sounds cleaner. Less is more."
            : "Acceptable for cutting a measured, narrow room mode in the bass. Less is more."
        return String(format: "Q %.2f is high: ", band.q)
            + "after a sound stops, this filter keeps ringing for about \(time) (time to fade by 60 dB). " + advice
    }

    /// Typwechsel: Q auf den Vorgabewert des neuen Typs, solange der alte Vorgabewert eingestellt war
    private func setType(_ t: EQBandType) {
        var b = band
        if abs(b.q - b.type.defaultQ) < 0.005 { b.q = t.defaultQ }
        b.type = t
        band = b
    }
}

// MARK: - Response curve with handles

struct EQPlot: View {
    let bands: [EQBand]
    let otherSide: [EQBand]?             // other channel when L/R are separate (dashed)
    let preampDb: Double
    let sampleRate: Double
    let editingRight: Bool
    @Binding var selected: UUID?
    let change: (UUID, Double, Double?) -> Void     // id, frequency, gain (nil = band without gain)
    let add: (Double, Double) -> Void
    @State private var hover: CGPoint?

    static let range = 24.0                          // ± dB
    private let points = 320

    private struct Geo {
        let size: CGSize
        let left: CGFloat = 42, right: CGFloat = 14, top: CGFloat = 10, bottom: CGFloat = 22
        var w: CGFloat { max(1, size.width - left - right) }
        var h: CGFloat { max(1, size.height - top - bottom) }
        func x(_ f: Double) -> CGFloat { left + w * CGFloat(log(f / 20) / log(1000.0)) }
        func f(_ x: CGFloat) -> Double { min(max(20 * pow(1000.0, Double((x - left) / w)), 10), 20000) }
        func y(_ db: Double) -> CGFloat {
            let r = EQPlot.range
            return top + h * CGFloat((r - min(max(db, -r), r)) / (2 * r))
        }
        func db(_ y: CGFloat) -> Double { EQPlot.range - Double((y - top) / h) * 2 * EQPlot.range }
    }

    var body: some View {
        GeometryReader { proxy in
            let g = Geo(size: proxy.size)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in draw(&ctx, g) }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): hover = p
                        case .ended: hover = nil
                        }
                    }
                    .onTapGesture(count: 2) {
                        guard let p = hover, p.x >= g.left, p.x <= g.left + g.w else { return }
                        add(Self.roundFreq(g.f(p.x)), (g.db(p.y) * 2).rounded() / 2)
                    }
                ForEach(Array(bands.enumerated()), id: \.element.id) { index, band in
                    handle(band, index: index, g: g)
                }
            }
            .coordinateSpace(name: "eqplot")
        }
    }

    private func handle(_ band: EQBand, index: Int, g: Geo) -> some View {
        let color = EQEditorView.palette[index % EQEditorView.palette.count]
        let isSel = selected == band.id
        let y = band.type.hasGain ? band.gainDb : 0
        return ZStack {
            Circle().fill(color.opacity(band.enabled ? 0.95 : 0.35))
            Circle().strokeBorder(isSel ? Color.primary : Color.black.opacity(0.5), lineWidth: isSel ? 2 : 1)
            Text("\(index + 1)").font(.system(size: 9, weight: .bold)).foregroundStyle(.black.opacity(0.75))
        }
        .frame(width: 18, height: 18)
        .position(x: g.x(min(max(band.freqHz, 20), 20000)), y: g.y(y))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("eqplot"))
                .onChanged { v in
                    selected = band.id
                    let f = Self.roundFreq(g.f(v.location.x))
                    let gain: Double? = band.type.hasGain
                        ? min(max((g.db(v.location.y) * 10).rounded() / 10, EQBand.gainRange.lowerBound), EQBand.gainRange.upperBound)
                        : nil
                    change(band.id, f, gain)
                }
        )
        .help("Band \(index + 1): \(band.type.title) \(FreqFormat.text(band.freqHz))"
              + (band.type.hasGain ? String(format: " %+.1f dB", band.gainDb) : "") + String(format: " Q %.2f", band.q))
    }

    /// 3 significant digits (63.4 Hz, 1250 Hz, 12 500 Hz)
    static func roundFreq(_ f: Double) -> Double {
        let step = pow(10, floor(log10(max(f, 1))) - 2)
        return min(max((f / step).rounded() * step, EQBand.freqRange.lowerBound), EQBand.freqRange.upperBound)
    }

    private func draw(_ ctx: inout GraphicsContext, _ g: Geo) {
        let ink = Color.secondary
        // grid
        var grid = Path()
        for f in [20.0, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000] {
            grid.move(to: CGPoint(x: g.x(f), y: g.top)); grid.addLine(to: CGPoint(x: g.x(f), y: g.top + g.h))
            let label = f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
            ctx.draw(Text(label).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: g.x(f), y: g.top + g.h + 11))
        }
        for db in stride(from: Self.range, through: -Self.range, by: -6) {
            grid.move(to: CGPoint(x: g.left, y: g.y(db))); grid.addLine(to: CGPoint(x: g.left + g.w, y: g.y(db)))
            ctx.draw(Text(db == 0 ? "0" : String(format: "%+.0f", db)).font(.caption2).foregroundColor(.secondary),
                     at: CGPoint(x: g.left - 18, y: g.y(db)))
        }
        ctx.stroke(grid, with: .color(ink.opacity(0.18)), lineWidth: 0.5)
        var zero = Path()
        zero.move(to: CGPoint(x: g.left, y: g.y(0))); zero.addLine(to: CGPoint(x: g.left + g.w, y: g.y(0)))
        ctx.stroke(zero, with: .color(ink.opacity(0.5)), lineWidth: 0.8)

        let freqs = (0..<points).map { 20 * pow(1000.0, Double($0) / Double(points - 1)) }
        func curve(_ values: [Double]) -> Path {
            var p = Path()
            for (i, f) in freqs.enumerated() {
                let pt = CGPoint(x: g.x(f), y: g.y(values[i]))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            return p
        }
        // single bands (faint fill towards 0 dB)
        for (k, b) in bands.enumerated() where b.enabled {
            let v = freqs.map { EQMath.bandDb(b, at: $0, sampleRate: sampleRate) }
            var area = curve(v)
            area.addLine(to: CGPoint(x: g.x(freqs[points - 1]), y: g.y(0)))
            area.addLine(to: CGPoint(x: g.x(freqs[0]), y: g.y(0)))
            area.closeSubpath()
            let c = EQEditorView.palette[k % EQEditorView.palette.count]
            ctx.fill(area, with: .color(c.opacity(selected == b.id ? 0.22 : 0.10)))
            ctx.stroke(curve(v), with: .color(c.opacity(selected == b.id ? 0.9 : 0.45)), lineWidth: selected == b.id ? 1.4 : 0.8)
        }
        // other channel (dashed) and total of the edited channel
        if let other = otherSide {
            let v = freqs.map { EQMath.totalDb(other, preampDb: preampDb, at: $0, sampleRate: sampleRate) }
            ctx.stroke(curve(v), with: .color(Color.primary.opacity(0.45)), style: StrokeStyle(lineWidth: 1.3, dash: [5, 4]))
        }
        let total = freqs.map { EQMath.totalDb(bands, preampDb: preampDb, at: $0, sampleRate: sampleRate) }
        ctx.stroke(curve(total), with: .color(Color.accentColor), style: StrokeStyle(lineWidth: 2.2, lineJoin: .round))

        // legend + hover readout
        let side = otherSide == nil ? "L + R" : (editingRight ? "Right (dashed: left)" : "Left (dashed: right)")
        ctx.draw(Text(side).font(.caption).foregroundColor(.secondary),
                 at: CGPoint(x: g.left + 8, y: g.top + 10), anchor: .leading)
        if let p = hover, p.x >= g.left, p.x <= g.left + g.w, p.y >= g.top, p.y <= g.top + g.h {
            let f = g.f(p.x)
            let v = EQMath.totalDb(bands, preampDb: preampDb, at: f, sampleRate: sampleRate)
            ctx.draw(Text("\(FreqFormat.text(f)) · \(String(format: "%+.1f dB", v))").font(.caption.monospacedDigit())
                        .foregroundColor(.secondary),
                     at: CGPoint(x: g.left + g.w - 8, y: g.top + 10), anchor: .trailing)
            var cross = Path()
            cross.move(to: CGPoint(x: p.x, y: g.top)); cross.addLine(to: CGPoint(x: p.x, y: g.top + g.h))
            ctx.stroke(cross, with: .color(ink.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        }
    }
}

// MARK: - Tips

/// Collapsible tips for room correction with an equalizer (Settings › Room / Speaker › Equalizer).
struct EQTipsView: View {
    @AppStorage("eqTipsExpanded") private var expanded = false

    private struct Tip: Identifiable {
        let id: Int
        let icon: String
        let title: String
        let text: String
    }

    private let tips: [Tip] = [
        Tip(id: 1, icon: "minus.magnifyingglass", title: "Less is more",
            text: "Use as few bands as possible and only correct what you have measured. Every band also shifts the "
                + "timing (phase) of the sound around its frequency."),
        Tip(id: 2, icon: "waveform.path.ecg", title: "Keep Q low – Q above about 4 rings",
            text: "A narrow filter is a resonance: it keeps sounding after the music stops (post-ringing) and smears "
                + "transients. The ringing gets longer with higher Q and at lower frequencies. Use Q above 4 only to "
                + "cut a measured, narrow room mode in the bass – never to boost. Above about 300 Hz stay at Q 2 or lower. "
                + "Bands with Q above 4 show their ringing time."),
        Tip(id: 3, icon: "arrow.down.to.line", title: "Cut before boost",
            text: "Lower peaks instead of filling dips. Most dips are cancellations by reflections: a boost there only "
                + "helps at one spot, costs headroom and drives amplifier and speaker harder – the dip stays."),
        Tip(id: 4, icon: "gauge.with.dots.needle.33percent", title: "Leave headroom",
            text: "Every boost needs the same amount of preamp reduction, otherwise the output clips. Press Auto and "
                + "watch Output Peak above."),
        Tip(id: 5, icon: "dial.low", title: "Correct the bass, shape the rest",
            text: "Below roughly 200–300 Hz room modes dominate, targeted cuts help most there. Above, you mainly hear "
                + "the speaker plus reflections: use broad, gentle bells or shelves rather than many narrow bands."),
        Tip(id: 6, icon: "mic", title: "Measure well",
            text: "Average several microphone positions around the listening spot (or a moving-mic measurement) and use "
                + "1/6 to 1/3-octave smoothing above 300 Hz. Correcting a single point makes everywhere else worse."),
        Tip(id: 7, icon: "chart.line.downtrend.xyaxis", title: "Aim for a gentle tilt, not flat",
            text: "A ruler-flat response in the room usually sounds bright and thin. Most listeners prefer a slow "
                + "downward tilt from bass to treble of roughly 0.5–1 dB per octave."),
        Tip(id: 8, icon: "hifispeaker", title: "Respect the speaker's limits",
            text: "Don't boost below the lowest frequency the speaker can play. A high-pass at that limit protects "
                + "small speakers and saves headroom."),
        Tip(id: 9, icon: "ear", title: "Compare at the same loudness",
            text: "Switch with BYPASS and match the level: the louder version almost always sounds “better”."),
        Tip(id: 10, icon: "function", title: "Equalizer or convolution?",
            text: "These filters are minimum-phase, like an analog EQ – ideal for room modes in the bass. For corrections "
                + "of timing, phase and many fine details use a convolution filter (WAV) from REW, Acourate or DRC."),
    ]

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 18, alignment: .topLeading),
                                GridItem(.flexible(), spacing: 18, alignment: .topLeading)],
                      alignment: .leading, spacing: 12) {
                ForEach(tips) { tip in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: tip.icon)
                            .font(.system(size: 15))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tip.title).font(.callout.weight(.semibold))
                            Text(tip.text).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Label("Tips for room correction with an equalizer", systemImage: "lightbulb")
                .font(.headline)
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.18)))
    }
}
