// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI
import AppKit

/// Main window: matte black printed faceplate, warm key light from the upper left.
/// Coordinates follow a fixed grid (faceplate 780 × 502 pt):
///   label row y 84 · readouts y 98–122 · meter frame with slide switch y 81–265 · Room/Speaker y 279–330 ·
///   correction type (LEDs) y 340 · key labels y 360 · all five keys on the common row y 402.
struct MainPanelView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @StateObject private var windowBox = WindowBox()
    @State private var dragStart: DragStart?

    private struct DragStart {
        let mouse: NSPoint
        let origin: NSPoint
    }

    /// Size of the whole device at 100 % (bezel 10 pt on every side around the faceplate)
    static let deviceSize = CGSize(width: 800, height: 522)
    private let bezelRadius: CGFloat = 14

    private let W: CGFloat = 780, H: CGFloat = 502
    private var cx: CGFloat { W / 2 }
    private let axL: CGFloat = 86
    private var axR: CGFloat { W - 86 }

    var body: some View {
        let k = model.uiScale
        let w = Self.deviceSize.width * k, h = Self.deviceSize.height * k
        // macOS adds the height of the hidden title bar to the window. The layout frame is made
        // shorter by exactly that amount, so the window ends where the panel ends.
        return panel
            .scaleEffect(k, anchor: .topLeading)
            .frame(width: w, height: h, alignment: .topLeading)
            .frame(width: w, height: max(1, h - windowBox.topInset), alignment: .top)
            .background(FramelessWindow(box: windowBox))    // the panel IS the window
            .gesture(windowDrag)                             // grab the panel anywhere to move it
            .ignoresSafeArea()
            .clearWindowBackground()
            // the meter needle only runs while the panel can be seen
            .onChange(of: windowBox.isVisible) { visible in MeterModel.shared.setConsumer("main", active: visible) }
            .onAppear { if windowBox.isVisible { MeterModel.shared.setConsumer("main", active: true) } }
            .onDisappear { MeterModel.shared.setConsumer("main", active: false) }
            .contextMenu { WindowSizeMenu(scale: $model.uiScale, scales: AppModel.uiScales) }
    }

    /// The device at 100 %; scaled as a whole for the other sizes.
    private var panel: some View {
        ZStack(alignment: .topLeading) {
            // Bezel (darker black print) – its rounded outline is the window's shape
            RoundedRectangle(cornerRadius: bezelRadius).fill(Panel.bezel)
            PrintLayers(highlight: 0.027, shadow: 0.25)
                .clipShape(RoundedRectangle(cornerRadius: bezelRadius))
            RoundedRectangle(cornerRadius: bezelRadius)
                .strokeBorder(LinearGradient(colors: [Panel.warmLight.opacity(0.14), .black.opacity(0.6)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .allowsHitTesting(false)

            faceplate
                .frame(width: W, height: H)
                .offset(x: 10, y: 10)
        }
        .frame(width: Self.deviceSize.width, height: Self.deviceSize.height)
        .clipShape(RoundedRectangle(cornerRadius: bezelRadius))
    }

    /// Moves the window while the panel background is dragged. Controls with their own
    /// gestures (faders, keys, switches) take priority, so they keep working normally.
    private var windowDrag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in
                guard let w = windowBox.window else { return }
                let mouse = NSEvent.mouseLocation
                if dragStart == nil { dragStart = DragStart(mouse: mouse, origin: w.frame.origin) }
                guard let start = dragStart else { return }
                w.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                         y: start.origin.y + mouse.y - start.mouse.y))
            }
            .onEnded { _ in dragStart = nil }
    }

    // MARK: Faceplate

    private var faceplate: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12)
                .fill(Panel.face)
                .shadow(color: .black.opacity(0.8), radius: 4, x: 0, y: 3)
            Group {
                PrintLayers()
                WarmLighting()
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Panel.chamfer(), lineWidth: 1.5)
                .allowsHitTesting(false)

            // Window controls (top left) – the panel has no system title bar
            RecessedRoundButton(systemImage: "xmark", help: "Close window – Velar Core keeps running in the menu bar (⌘W)",
                                diameter: 18) {
                windowBox.window?.close()
            }
            .position(x: 28, y: 28)
            RecessedRoundButton(systemImage: "minus", help: "Minimize (⌘M)", diameter: 18) {
                windowBox.window?.miniaturize(nil)
            }
            .position(x: 52, y: 28)

            // Window size (top right)
            PrintedLabel(text: "SIZE", size: 9).position(x: W - 122, y: 28)
            SizeSelector().frame(width: 52, height: 20).position(x: W - 72, y: 28)

            // Engraved names
            // Both engravings look unchanged – a click opens the analyzer / goniometer (no button graphics)
            Engraved(text: "Velar Core", font: .custom("AvenirNext-Bold", size: 19), tracking: 1, paintFilled: true)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture {
                    openWindow(id: "spectrum")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onHover { inside in
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .help("Spectrum Analyzer (⇧⌘A)")
                .position(x: cx, y: 28)
            Engraved(text: "Velar.Audio", font: .custom("AvenirNext-Bold", size: 20), tracking: 2, paintFilled: true)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture {
                    openWindow(id: "gonio")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onHover { inside in
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .help("Goniometer (⌘G)")
                .position(x: cx, y: H - 27)

            // Shadow gaps
            GrooveH(length: W - 88).position(x: cx, y: 55)
            GrooveH(length: W - 88).position(x: cx, y: H - 53)
            GrooveV(length: 350).position(x: 181, y: 251)
            GrooveV(length: 350).position(x: W - 181, y: 251)

            lowCutModule
            highCutModule
            centerModule
            footer

            // kurze Meldung: Ausgabegerät fehlt / wieder verbunden
            DeviceNoticeToast()
                .frame(width: 420)
                .position(x: cx, y: 82)
        }
    }


    // MARK: Fader modules

    private var lowCutModule: some View {
        faderModule(axis: axL, title: "LOW CUT",
                    hz: model.lowCutHz, isOn: $model.lowCutOn,
                    position: logBinding(\.lowCutHz, AppModel.lowCutRange),
                    marks: marks([(20, "20"), (40, "40"), (60, "60"), (100, "100"), (200, "200 Hz")], AppModel.lowCutRange),
                    labelsRight: true)
    }

    private var highCutModule: some View {
        faderModule(axis: axR, title: "HIGH CUT",
                    hz: model.highCutHz, isOn: $model.highCutOn,
                    position: logBinding(\.highCutHz, AppModel.highCutRange),
                    marks: marks([(2000, "2k"), (4000, "4k"), (8000, "8k"), (12000, "12k"), (20000, "20 kHz")], AppModel.highCutRange),
                    labelsRight: false)
    }

    @ViewBuilder
    private func faderModule(axis: CGFloat, title: String, hz: Double, isOn: Binding<Bool>,
                             position: Binding<Double>, marks: [FaderMark], labelsRight: Bool) -> some View {
        PrintedLabel(text: title).position(x: axis, y: 84)

        AmberWindow { AmberText(text: FreqFormat.text(hz), size: 12, lit: isOn.wrappedValue) }
            .frame(width: 84, height: 24)
            .position(x: axis, y: 110)

        PanelFader(value: position, active: isOn.wrappedValue, marks: marks, labelsRight: labelsRight)
            .position(x: axis, y: 246)

        PanelKey(isOn: isOn, ledColor: Panel.amber, help: isOn.wrappedValue ? "Turn \(title.lowercased()) off" : "Turn \(title.lowercased()) on") {
            Image(systemName: "power")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isOn.wrappedValue ? Panel.orange : Panel.iconOff)
                .shadow(color: isOn.wrappedValue ? Panel.orange.opacity(0.6) : .clear, radius: 3)
        }
        .position(x: axis, y: keyRowY)
    }

    // MARK: Center module

    @ViewBuilder
    private var centerModule: some View {
        // Meter at the top, Room / Speaker in the middle, keys on the common bottom row (y 396)
        AnalogMeter()                     // frame y 81–265, incl. the dBFS / LUFS-I slide switch
            .position(x: cx, y: 81 + AnalogMeter.frameSize.height / 2)

        PrintedLabel(text: "ROOM / SPEAKER").position(x: cx, y: 279)
        RoomSpeakerDisplay()
            .frame(width: 320, height: 40)
            .position(x: cx, y: 310)

        // Which kind of correction is running: convolution (WAV) and/or equalizer
        CorrectionIndicator()
            .position(x: cx, y: 340)

        PrintedLabel(text: "MONO").position(x: cx - 110, y: 360)
        PrintedLabel(text: "MID FOCUS").position(x: cx, y: 360)
        PrintedLabel(text: "BYPASS").position(x: cx + 110, y: 360)

        PanelKey(isOn: $model.mono, ledColor: Panel.amber,
                 help: "Mono: \(MonoModeName.titles[model.monoMode]) (change in Settings)") {
            Text(MonoModeName.short[model.monoMode])
                .font(.custom("AvenirNext-Bold", size: 10)).tracking(1)
                .foregroundStyle(model.mono ? Panel.orange : Panel.iconOff)
                .shadow(color: model.mono ? Panel.orange.opacity(0.5) : .clear, radius: 3)
        }
        .position(x: cx - 110, y: keyRowY)
        PanelKey(isOn: $model.midFocus, ledColor: Panel.amber, help: "Band-pass 200 Hz – 2 kHz") { EmptyView() }
            .position(x: cx, y: keyRowY)
        PanelKey(isOn: Binding(get: { !model.enabled }, set: { model.enabled = !$0 }),
                 ledColor: Panel.red, help: "Bypass the room correction (convolution or equalizer)") { EmptyView() }
            .position(x: cx + 110, y: keyRowY)
    }

    /// Common bottom row of all five keys
    private let keyRowY: CGFloat = 402


    // MARK: Footer

    private var footer: some View {
        Group {
            HStack(spacing: 8) {
                LEDDot(on: true, color: status.color, size: 7)
                PrintedLabel(text: status.text, size: 9)
            }
            .help(status.detail)
            .frame(width: 260, alignment: .leading)
            .position(x: 52 + 130, y: H - 27)

            RecessedRoundButton(systemImage: "gearshape", help: "Settings (⌘,)") {
                openWindow(id: "prefs")
                NSApp.activate(ignoringOtherApps: true)
            }
            .position(x: W - 60, y: H - 27)
        }
    }

    private var status: (color: Color, text: String, detail: String) {
        if model.virtualDeviceMissing {
            return (Panel.red, "BLACKHOLE MISSING", "Install BlackHole in Terminal: brew install blackhole-2ch")
        }
        if !model.engineRunning {
            return (Panel.red, "OFFLINE", model.warning ?? "Audio is stopped – see Settings")
        }
        if let e = model.filterError { return (Panel.amber, "FILTER ERROR", e) }
        if !model.systemOutputRouted {
            return (Panel.amber, "NOT ROUTED", "The system output is not routed through Velar Core – see Settings")
        }
        return (Panel.green, "ACTIVE", "Audio engine running")
    }

    // MARK: Helpers

    /// Fader position (0…1) ↔ frequency on a log scale
    private func logBinding(_ key: ReferenceWritableKeyPath<AppModel, Double>, _ range: ClosedRange<Double>) -> Binding<Double> {
        let span = log10(range.upperBound / range.lowerBound)
        return Binding(
            get: { log10(model[keyPath: key] / range.lowerBound) / span },
            set: { model[keyPath: key] = range.lowerBound * pow(10, $0 * span) }
        )
    }

    private func marks(_ list: [(Double, String)], _ range: ClosedRange<Double>) -> [FaderMark] {
        let span = log10(range.upperBound / range.lowerBound)
        return list.map { FaderMark(pos: log10($0.0 / range.lowerBound) / span, label: $0.1) }
    }
}

// MARK: - Room / Speaker display with picker

struct RoomSpeakerDisplay: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var showList = false

    var body: some View {
        Button { showList.toggle() } label: {
            AmberWindow {
                HStack(spacing: 10) {
                    AmberText(text: displayName, size: 16, lit: model.isSystemMode || model.activeRoom != nil)
                    Spacer(minLength: 8)
                    AmberText(text: rightText, size: 11)
                        .opacity(0.75)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Panel.amber.opacity(0.75))
                }
                .padding(.horizontal, 16)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .popover(isPresented: $showList, arrowEdge: .bottom) {
            RoomListPopover(close: { showList = false },
                            manage: {
                                showList = false
                                openWindow(id: "prefs")
                                NSApp.activate(ignoringOtherApps: true)
                            })
                .environmentObject(model)
        }
    }

    private var displayName: String {
        if model.isSystemMode, let sys = model.activeSystem { return sys.name }
        return model.activeRoom?.name ?? "Select…"
    }

    private var rightText: String {
        if model.waitingForOutput != nil { return "NO DEVICE" }
        guard model.engineRunning else { return "—" }
        let rate = RateFormat.text(Int(model.currentRate))
        if model.isSystemMode, let sys = model.activeSystem { return "\(sys.speakers.count) SPK · \(rate)" }
        if model.activeRoom != nil && model.activeFilterRate == 0 { return "NO FILTER · \(rate)" }
        return model.activeFilterResampled ? "\(rate) ↻" : rate
    }

    private var helpText: String {
        if let w = model.waitingForOutput { return "\(w) is not connected – no output. Connects automatically when it is back." }
        if model.isSystemMode { return "Speaker system: \(model.activeFilterText) – click to choose" }
        if model.activeFilterResampled {
            return "Filter converted from \(RateFormat.text(model.activeFilterRate)) – click to choose a room / speaker"
        }
        return "Click to choose a room / speaker"
    }
}

/// Two printed LEDs under the Room / Speaker display: which kind of correction runs.
/// Both can be lit in a speaker system that mixes convolution and equalizer. Dimmed while BYPASS is on.
struct CorrectionIndicator: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let running = model.engineRunning
        return HStack(spacing: 22) {
            lamp("CONVOLUTION", on: running && model.activeCorrection.convolution)
            lamp("EQUALIZER", on: running && model.activeCorrection.equalizer)
        }
        .padding(.horizontal, 8).padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            openWindow(id: "prefs")
            NSApp.activate(ignoringOtherApps: true)
        }
        .help(helpText)
    }

    private func lamp(_ title: String, on: Bool) -> some View {
        HStack(spacing: 6) {
            LEDDot(on: on, color: Panel.amber, size: 6)
                .opacity(on && !model.enabled ? 0.4 : 1)
            PrintedLabel(text: title, size: 8)
                .opacity(on ? 1 : 0.55)
        }
    }

    private var helpText: String {
        let c = model.activeCorrection
        let kind: String
        switch (c.convolution, c.equalizer) {
        case (true, true):   kind = "convolution and equalizer"
        case (true, false):  kind = "convolution (WAV filters)"
        case (false, true):  kind = "equalizer"
        case (false, false): kind = "none"
        }
        return "Active correction: \(kind)\(model.enabled ? "" : " – bypassed")."
            + " Choose convolution or equalizer per Room / Speaker in Settings (click)."
    }
}

struct RoomListPopover: View {
    @EnvironmentObject var model: AppModel
    let close: () -> Void
    let manage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.rooms.isEmpty {
                Text("No rooms / speakers yet").foregroundStyle(.secondary).padding(8)
            }
            ForEach(model.rooms) { room in
                RoomPopoverRow(name: room.name,
                               detail: rateSummary(room),
                               active: !model.isSystemMode && room.name == model.activeRoomName) {
                    model.selectRoom(room.name)
                    close()
                }
            }
            let systems = model.systems.filter { !$0.speakers.isEmpty }
            if !systems.isEmpty {
                Divider().padding(.vertical, 4)
                Text("SPEAKER SYSTEMS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                ForEach(systems) { sys in
                    RoomPopoverRow(name: sys.name,
                                   detail: "\(sys.speakers.count) speakers · crossover",
                                   active: model.isSystemMode && model.activeSystemID == sys.id) {
                        model.activeSystemID = sys.id
                        close()
                    }
                }
            }
            Divider().padding(.vertical, 4)
            RoomPopoverRow(name: "Manage Rooms / Speakers / Systems…", detail: nil, active: false, icon: "gearshape", action: manage)
        }
        .padding(6)
        .frame(width: 300)
    }

    private func rateSummary(_ room: Room) -> String? {
        let rs = RoomSettingsStore.shared.settings(for: room.name)
        if rs.correction == .equalizer { return "Equalizer · \(rs.eq.summary)" }
        let rates = Set(room.files.map(\.sampleRate)).sorted()
        guard !rates.isEmpty else { return "no files" }
        return rates.map { RateFormat.text($0) }.joined(separator: " · ")
    }
}

struct RoomPopoverRow: View {
    let name: String
    let detail: String?
    let active: Bool
    var icon: String = "checkmark"
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .opacity(icon == "checkmark" ? (active ? 1 : 0) : 0.7)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 13, weight: active ? .semibold : .regular))
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Color.accentColor.opacity(0.15) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

enum FreqFormat {
    /// 63 Hz · 12.5 kHz
    static func text(_ hz: Double) -> String {
        hz < 1000 ? String(format: "%.0f Hz", hz) : String(format: "%.1f kHz", hz / 1000)
    }
}

// MARK: - Window size selector

struct SizeSelector: View {
    @EnvironmentObject var model: AppModel
    @State private var showList = false

    var body: some View {
        Button { showList.toggle() } label: {
            AmberWindow(cornerRadius: 5) {
                HStack(spacing: 4) {
                    AmberText(text: "\(Int(model.uiScale * 100))%", size: 10.5)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundStyle(Panel.amber.opacity(0.75))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Window size (⌘+ / ⌘- / ⌘0)")
        .popover(isPresented: $showList, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(AppModel.uiScales.reversed(), id: \.self) { scale in
                    RoomPopoverRow(name: "\(Int(scale * 100)) %",
                                   detail: "\(Int(MainPanelView.deviceSize.width * scale)) × \(Int(MainPanelView.deviceSize.height * scale)) pt",
                                   active: abs(scale - model.uiScale) < 0.001) {
                        model.uiScale = scale
                        showList = false
                    }
                }
            }
            .padding(6)
            .frame(width: 180)
        }
    }
}


/// Small message over the top of the panel when the output device is missing or connected again.
/// Appears for a few seconds; the Room / Speaker display keeps showing “NO DEVICE” while it is missing.
struct DeviceNoticeToast: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            if let n = model.deviceNotice {
                HStack(spacing: 10) {
                    Image(systemName: n.connected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(n.connected ? Color.green : Panel.amber)
                    Text(n.text)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 9)
                        .fill(Color.black.opacity(0.86))
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .strokeBorder((n.connected ? Color.green : Panel.amber).opacity(0.55), lineWidth: 1))
                        .shadow(color: .black.opacity(0.6), radius: 8, y: 3)
                )
                .id(n.id)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.deviceNotice)
        .allowsHitTesting(false)
    }
}
