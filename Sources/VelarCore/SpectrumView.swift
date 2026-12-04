// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI
import AppKit
import CEngine

// MARK: - Settings (persisted)

/// Analyzer settings. Kept apart from the curve data, so the controls do not redraw 60 times a second.
final class SpectrumSettings: ObservableObject {
    static let shared = SpectrumSettings()
    private let d = UserDefaults.standard

    static let channels    = ["L+R", "LEFT", "RIGHT", "SIDE"]
    static let channelInfo = ["Sum of both channels (mid)", "Left channel only", "Right channel only", "Side signal (L−R) – what disappears in mono"]
    static let fftSizes    = [4096, 8192, 16384, 32768]
    static let resolutions = ["4K", "8K", "16K", "32K"]
    static let smoothings  = ["OFF", "1/12 OCT", "1/6 OCT", "1/3 OCT"]
    static let smoothingInfo = ["Every FFT line – peaks stay visible", "Light smoothing", "Medium smoothing",
                                "Strong smoothing – the tonal balance, like a room measurement"]
    static let speeds      = ["FAST", "MEDIUM", "SLOW", "LONG"]
    static let speedInfo   = ["Averaging 0.12 s", "Averaging 0.5 s", "Averaging 2 s",
                              "Long-term average since the last reset – ideal for comparing rooms / filters"]
    static let tilts: [Float] = [0, 3, 4.5]
    static let tiltTitles  = ["0 dB", "3 dB", "4.5 dB"]
    static let tiltInfo    = ["No tilt – white noise looks flat", "+3 dB/oct around 1 kHz – pink noise looks flat",
                              "+4.5 dB/oct around 1 kHz – typical music looks roughly flat"]
    static let ranges: [Double] = [60, 90, 120]
    static let rangeTitles = ["60 dB", "90 dB", "120 dB"]

    @Published var channel: Int    { didSet { save(channel, "spec.channel") } }
    @Published var resolution: Int { didSet { save(resolution, "spec.resolution") } }
    @Published var smoothing: Int  { didSet { save(smoothing, "spec.smoothing") } }
    @Published var speed: Int      { didSet { save(speed, "spec.speed") } }
    @Published var tilt: Int       { didSet { save(tilt, "spec.tilt") } }
    @Published var range: Int      { didSet { d.set(range, forKey: "spec.range") } }
    @Published var post: Bool      { didSet { d.set(post, forKey: "spec.post"); vc_spectrum_tap_source(post ? 1 : 0); SpectrumModel.shared.restart() } }
    @Published var peakHold: Bool  { didSet { d.set(peakHold, forKey: "spec.peak"); if peakHold { SpectrumModel.shared.resetPeak() } } }
    @Published var hasReference = false
    @Published var capturing = false           // CAPTURE key pressed = recording
    /// Own window size, independent of the main window (default 50 %)
    @Published var windowScale: Double { didSet { d.set(windowScale, forKey: "spec.scale") } }
    static let windowScales: [Double] = [0.25, 0.5, 0.75, 1.0]

    private init() {
        let ud = UserDefaults.standard
        ud.register(defaults: ["spec.resolution": 1, "spec.smoothing": 2, "spec.speed": 1, "spec.tilt": 2,
                               "spec.range": 1, "spec.peak": true, "spec.scale": 0.5])
        func idx(_ key: String, _ count: Int) -> Int { min(max(ud.integer(forKey: key), 0), count - 1) }
        channel = idx("spec.channel", Self.channels.count)
        resolution = idx("spec.resolution", Self.fftSizes.count)
        smoothing = idx("spec.smoothing", Self.smoothings.count)
        speed = idx("spec.speed", Self.speeds.count)
        tilt = idx("spec.tilt", Self.tilts.count)
        range = idx("spec.range", Self.ranges.count)
        post = ud.bool(forKey: "spec.post")
        peakHold = ud.bool(forKey: "spec.peak")
        let sc = ud.double(forKey: "spec.scale")
        windowScale = Self.windowScales.contains(sc) ? sc : 0.5
    }

    private func save(_ v: Int, _ key: String) {
        d.set(v, forKey: key)
        SpectrumModel.shared.applySettings()
    }

    var rangeDb: Double { Self.ranges[range] }
}

// MARK: - Data

/// Runs the analysis (C, spectrum.c) on the samples of the engine's analyzer tap, 60 times a second –
/// only while the window can be seen. The curve has `points` values on a log frequency axis 20 Hz – 20 kHz.
///
/// Life cycle (CPU only while visible):
/// - start(): window visible → engine tap on, 60 Hz timer on
/// - pause(): minimized / covered / app hidden → tap and timer off; averaging, capture, reference are kept
/// - stop():  window closed → like pause, plus the analysis memory is freed
final class SpectrumModel: ObservableObject {
    static let shared = SpectrumModel()

    static let points = 600
    static let fMin: Float = 20
    static let fMax: Float = 20000

    @Published private(set) var curve: [Float] = []
    @Published private(set) var peak: [Float] = []
    @Published private(set) var reference: [Float]?
    /// CAPTURE: outline of the frequency response, energy-averaged over the recording time
    @Published private(set) var capture: [Float]?
    @Published private(set) var captureSeconds = 0.0
    @Published private(set) var captureRecording = false

    private var spec: OpaquePointer?
    private var buffer = [Float](repeating: 0, count: 2 * 16384)
    private var curveBuf = [Float](repeating: -200, count: SpectrumModel.points)
    private var peakBuf = [Float](repeating: -200, count: SpectrumModel.points)
    private var captureBuf = [Float](repeating: -200, count: SpectrumModel.points)
    private var timer: Timer?
    private var configuredRate = 0.0
    private var dirty = true

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        if spec == nil {
            spec = vc_spectrum_create()
            configuredRate = vc_engine_sample_rate()
            applySettings()
        }
        vc_spectrum_tap_source(SpectrumSettings.shared.post ? 1 : 0)
        vc_spectrum_tap_enable(1)
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func pause() {
        timer?.invalidate()
        timer = nil
        vc_spectrum_tap_enable(0)          // the audio thread no longer copies samples for the analyzer
    }

    func stop() {
        pause()
        if let s = spec { vc_spectrum_destroy(s) }
        spec = nil
        curve = []
        peak = []
        if captureRecording { setRecording(false) }   // the outline taken so far stays on screen
    }

    func applySettings() {
        guard let s = spec else { return }
        let st = SpectrumSettings.shared
        var cfg = VCSpectrumConfig(fftSize: Int32(SpectrumSettings.fftSizes[st.resolution]),
                                   channel: Int32(st.channel),
                                   speed: Int32(st.speed),
                                   smoothing: Int32(st.smoothing),
                                   tiltDbPerOct: SpectrumSettings.tilts[st.tilt],
                                   sampleRate: configuredRate > 0 ? configuredRate : 48000)
        vc_spectrum_configure(s, &cfg)
        dirty = true
    }

    /// Restart averaging and peak hold (RESET button, double-click on the screen, source switched).
    func restart() {
        if let s = spec { vc_spectrum_reset(s, 0) }
        dirty = true
    }

    func resetPeak() {
        if let s = spec { vc_spectrum_reset(s, 1) }
        dirty = true
    }

    /// REF: freeze the current curve as a reference – press again to clear it.
    func toggleReference() {
        if reference != nil {
            reference = nil
        } else if curve.contains(where: { $0 > -199 }) {
            reference = curve
        }
        SpectrumSettings.shared.hasReference = reference != nil
    }

    /// CAPTURE key: first press starts a new recording, second press stops it and holds the outline.
    func toggleCapture() {
        guard let s = spec else { return }
        if captureRecording {
            vc_spectrum_capture_stop(s)
            setRecording(false)
        } else {
            vc_spectrum_capture_start(s)
            capture = nil
            captureSeconds = 0
            setRecording(true)
        }
        dirty = true
    }

    /// Small reset button next to CAPTURE: stops a recording and removes the outline.
    func clearCapture() {
        if let s = spec { vc_spectrum_capture_clear(s) }
        capture = nil
        captureSeconds = 0
        setRecording(false)
    }

    private func setRecording(_ on: Bool) {
        captureRecording = on
        SpectrumSettings.shared.capturing = on
    }

    private func tick() {
        guard let s = spec else { return }
        let rate = vc_engine_sample_rate()
        if rate > 0, abs(rate - configuredRate) > 0.5 {
            configuredRate = rate
            applySettings()
        }

        let n = buffer.withUnsafeMutableBufferPointer { p in vc_spectrum_tap_read(p.baseAddress, 16384) }
        if n > 0 {
            buffer.withUnsafeBufferPointer { p in vc_spectrum_push(s, p.baseAddress, n) }
        }
        let updated = curveBuf.withUnsafeMutableBufferPointer { c in
            peakBuf.withUnsafeMutableBufferPointer { p in
                vc_spectrum_curve(s, Self.fMin, Self.fMax, Int32(Self.points), c.baseAddress, p.baseAddress)
            }
        }
        guard updated == 1 || dirty else { return }
        curve = curveBuf
        peak = peakBuf
        if captureRecording || dirty {
            var seconds = 0.0
            let has = captureBuf.withUnsafeMutableBufferPointer { c in
                vc_spectrum_capture_curve(s, Int32(Self.points), c.baseAddress, &seconds)
            }
            if has == 1 {
                capture = captureBuf
                if abs(seconds - captureSeconds) > 0.05 { captureSeconds = seconds }
            }
        }
        dirty = false
    }
}

// MARK: - Window

/// Separate frameless window in the printed material of the main panel.
/// Faceplate grid (880 × 510 pt): title y 28 · screen frame y 70–340 · controls y 368–438 · footer y 483.
/// Controls: six selectors x 82 + 90·i · keys PEAK 632, REF 714, CAPTURE 796 (reset ↺ beside its label).
struct SpectrumWindowView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var settings = SpectrumSettings.shared
    @StateObject private var windowBox = WindowBox()
    @State private var dragStart: DragStart?

    private struct DragStart {
        let mouse: NSPoint
        let origin: NSPoint
    }

    static let deviceSize = CGSize(width: 900, height: 530)
    private let bezelRadius: CGFloat = 14
    private let W: CGFloat = 880, H: CGFloat = 510
    private var cx: CGFloat { W / 2 }

    static let screenSize = CGSize(width: 822, height: 252)
    private let frameTop: CGFloat = 70

    var body: some View {
        let k = settings.windowScale          // own size (SIZE top right), not the main window's
        let w = Self.deviceSize.width * k, h = Self.deviceSize.height * k
        return device
            .scaleEffect(k, anchor: .topLeading)
            .frame(width: w, height: h, alignment: .topLeading)
            .frame(width: w, height: max(1, h - windowBox.topInset), alignment: .top)
            .background(FramelessWindow(box: windowBox))
            .gesture(windowDrag)
            .ignoresSafeArea()
            .clearWindowBackground()
            // Runs only while the window can be seen. Minimized / covered / app hidden = paused
            // (averaging, capture and reference are kept); closed = stopped and memory freed.
            .onChange(of: windowBox.isVisible) { visible in
                if visible { SpectrumModel.shared.start() } else { SpectrumModel.shared.pause() }
            }
            .onAppear { if windowBox.isVisible { SpectrumModel.shared.start() } }
            .onDisappear { SpectrumModel.shared.stop() }
            // right-click anywhere: size (also reachable at 25 %, where the SIZE selector is tiny)
            .contextMenu { WindowSizeMenu(scale: $settings.windowScale, scales: SpectrumSettings.windowScales) }
    }

    private var device: some View {
        ZStack(alignment: .topLeading) {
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

    private var faceplate: some View {
        let sw = Self.screenSize.width, sh = Self.screenSize.height
        let screenY = frameTop + (sh + 18) / 2
        let labelY: CGFloat = 368, selectorY: CGFloat = 396, keyY: CGFloat = 410
        return ZStack(alignment: .topLeading) {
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

            RecessedRoundButton(systemImage: "xmark", help: "Close the analyzer", diameter: 18) {
                windowBox.window?.close()
            }
            .position(x: 28, y: 28)
            RecessedRoundButton(systemImage: "minus", help: "Minimize", diameter: 18) {
                windowBox.window?.miniaturize(nil)
            }
            .position(x: 52, y: 28)
            Engraved(text: "Spectrum Analyzer", font: .custom("AvenirNext-Bold", size: 16), tracking: 1.5, paintFilled: true)
                .position(x: cx, y: 28)

            // Window size (top right, same place as on the main window)
            PrintedLabel(text: "SIZE", size: 9).position(x: W - 122, y: 28)
            ScaleSelector(scale: $settings.windowScale, scales: SpectrumSettings.windowScales,
                          baseSize: Self.deviceSize)
                .frame(width: 52, height: 20)
                .position(x: W - 72, y: 28)

            GrooveH(length: W - 48).position(x: cx, y: 55)
            GrooveH(length: W - 48).position(x: cx, y: H - 53)

            // Screen in a raised step of the plate
            RaisedStep(cornerRadius: 12)
                .frame(width: sw + 18, height: sh + 18)
                .position(x: cx, y: screenY)
            SpectrumScreen(engineRunning: model.engineRunning)
                .position(x: cx, y: screenY)

            // Controls
            selector("CHANNEL", 0, SpectrumSettings.channels, SpectrumSettings.channelInfo, $settings.channel,
                     help: "Which signal is analysed", labelY: labelY, y: selectorY)
            selector("RESOLUTION", 1, SpectrumSettings.resolutions, SpectrumSettings.fftSizes.map { resolutionInfo($0) },
                     $settings.resolution, help: "FFT size: more = finer in the bass, slower to react", labelY: labelY, y: selectorY)
            selector("SMOOTHING", 2, SpectrumSettings.smoothings, SpectrumSettings.smoothingInfo, $settings.smoothing,
                     help: "Fractional-octave smoothing", labelY: labelY, y: selectorY)
            selector("SPEED", 3, SpectrumSettings.speeds, SpectrumSettings.speedInfo, $settings.speed,
                     help: "Time averaging of the curve", labelY: labelY, y: selectorY)
            selector("TILT", 4, SpectrumSettings.tiltTitles, SpectrumSettings.tiltInfo, $settings.tilt,
                     help: "Slope per octave around 1 kHz (display only)", labelY: labelY, y: selectorY)
            selector("RANGE", 5, SpectrumSettings.rangeTitles, nil, $settings.range,
                     help: "Displayed level range below 0 dBFS", labelY: labelY, y: selectorY)

            PrintedLabel(text: "PEAK", size: 9).position(x: 632, y: labelY)
            PanelKey(isOn: $settings.peakHold, ledColor: Panel.amber,
                     help: "Peak hold: keeps the highest level per frequency (RESET clears it)") { EmptyView() }
                .position(x: 632, y: keyY)
            PrintedLabel(text: "REF", size: 9).position(x: 714, y: labelY)
            PanelKey(isOn: Binding(get: { settings.hasReference }, set: { _ in SpectrumModel.shared.toggleReference() }),
                     ledColor: Panel.amber,
                     help: "Reference: freezes the current curve as a dashed line for comparison – press again to clear") { EmptyView() }
                .position(x: 714, y: keyY)

            // CAPTURE with its own small reset button right beside the label (like LUFS-I on the meter)
            PrintedLabel(text: "CAPTURE", size: 9).position(x: 784.5, y: labelY)
            AluPushButton(systemImage: "arrow.counterclockwise", help: "Delete the captured outline") {
                SpectrumModel.shared.clearCapture()
            }
            .position(x: 828, y: labelY)
            PanelKey(isOn: Binding(get: { settings.capturing }, set: { _ in SpectrumModel.shared.toggleCapture() }),
                     ledColor: Panel.red,
                     help: "Capture: press to record the outline of the frequency response, press again to hold it. "
                         + "↺ deletes it.") { EmptyView() }
                .position(x: 796, y: keyY)

            footer
        }
    }

    private func resolutionInfo(_ n: Int) -> String {
        let rate = model.currentRate > 0 ? model.currentRate : 48000
        return String(format: "%d-point FFT · %.1f Hz per line · window %.0f ms", n, rate / Double(n), Double(n) / rate * 1000)
    }

    @ViewBuilder
    private func selector(_ title: String, _ index: Int, _ options: [String], _ info: [String]?, _ selection: Binding<Int>,
                          help: String, labelY: CGFloat, y: CGFloat) -> some View {
        let x = 82 + 90 * CGFloat(index)
        PrintedLabel(text: title, size: 9).position(x: x, y: labelY)
        OptionSelector(options: options, info: info, selection: selection, help: help)
            .frame(width: 78, height: 24)
            .position(x: x, y: y)
    }

    private var footer: some View {
        let y = H - 27
        let rate = model.currentRate > 0 ? model.currentRate : 48000
        let n = Double(SpectrumSettings.fftSizes[settings.resolution])
        return Group {
            PrintedLabel(text: "Δf \(String(format: "%.1f", rate / n)) Hz · \(RateFormat.text(Int(rate)))", size: 9)
                .opacity(0.7)
                .frame(width: 200, alignment: .leading)
                .position(x: 34 + 100, y: y)

            ZStack {
                PrintedLabel(text: "PRE", size: 9)
                    .onTapGesture { settings.post = false }
                    .offset(x: -54)
                AluSlideSwitch(isOn: $settings.post,
                               help: "PRE: incoming signal before any processing (like the meter) · "
                                   + "POST: after room correction, mono and filters (what the speakers get)")
                PrintedLabel(text: "POST", size: 9)
                    .onTapGesture { settings.post = true }
                    .offset(x: 56)
            }
            .frame(width: 180, height: 20)
            .position(x: cx, y: y)

            PrintedLabel(text: "RESET", size: 9)
                .onTapGesture { SpectrumModel.shared.restart() }
                .position(x: W - 92, y: y)
            AluPushButton(systemImage: "arrow.counterclockwise",
                          help: "Restart averaging and peak hold (also: double-click the screen)") {
                SpectrumModel.shared.restart()
            }
            .position(x: W - 55, y: y)
        }
    }
}

// MARK: - Window size selector (like SIZE on the main window, with its own value)

/// Context menu of a window: its size (25 / 50 / 75 / 100 %)
struct WindowSizeMenu: View {
    @Binding var scale: Double
    let scales: [Double]

    var body: some View {
        Picker("Window Size", selection: $scale) {
            ForEach(scales.reversed(), id: \.self) { s in
                Text("\(Int((s * 100).rounded())) %").tag(s)
            }
        }
    }
}

struct ScaleSelector: View {
    @Binding var scale: Double
    let scales: [Double]
    let baseSize: CGSize
    @State private var showList = false

    var body: some View {
        Button { showList.toggle() } label: {
            AmberWindow(cornerRadius: 5) {
                HStack(spacing: 4) {
                    AmberText(text: "\(Int((scale * 100).rounded()))%", size: 10.5)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundStyle(Panel.amber.opacity(0.75))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Size of this window (also: right-click the window, ⌘+ / ⌘-)")
        .popover(isPresented: $showList, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(scales.reversed(), id: \.self) { s in
                    RoomPopoverRow(name: "\(Int((s * 100).rounded())) %",
                                   detail: "\(Int(baseSize.width * s)) × \(Int(baseSize.height * s)) pt",
                                   active: abs(s - scale) < 0.001) {
                        scale = s
                        showList = false
                    }
                }
            }
            .padding(6)
            .frame(width: 180)
        }
    }
}

// MARK: - Option selector (amber window with list, like SIZE)

struct OptionSelector: View {
    let options: [String]
    let info: [String]?
    @Binding var selection: Int
    var help: String = ""
    @State private var showList = false

    var body: some View {
        Button { showList.toggle() } label: {
            AmberWindow(cornerRadius: 5) {
                HStack(spacing: 5) {
                    AmberText(text: options[min(max(selection, 0), options.count - 1)], size: 11)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundStyle(Panel.amber.opacity(0.75))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .popover(isPresented: $showList, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(0..<options.count, id: \.self) { i in
                    RoomPopoverRow(name: options[i], detail: info?[i], active: i == selection) {
                        selection = i
                        showList = false
                    }
                }
            }
            .padding(6)
            .frame(width: info == nil ? 150 : 290)
        }
    }
}

// MARK: - Screen

/// Plot area inside the screen (pt)
private enum Plot {
    static let left: CGFloat = 40
    static let right: CGFloat = SpectrumWindowView.screenSize.width - 14
    static let top: CGFloat = 12
    static let bottom: CGFloat = SpectrumWindowView.screenSize.height - 22

    static func x(_ f: Double) -> CGFloat {
        left + (right - left) * CGFloat(log(f / Double(SpectrumModel.fMin)) / log(Double(SpectrumModel.fMax / SpectrumModel.fMin)))
    }
    static func freq(_ x: CGFloat) -> Double {
        Double(SpectrumModel.fMin) * pow(Double(SpectrumModel.fMax / SpectrumModel.fMin), Double((x - left) / (right - left)))
    }
    static func y(_ db: Double, range: Double) -> CGFloat {
        top + (bottom - top) * CGFloat(min(max(-db / range, 0), 1))
    }
}

private struct SpectrumScreen: View {
    let engineRunning: Bool
    @ObservedObject private var settings = SpectrumSettings.shared
    private let size = SpectrumWindowView.screenSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(RadialGradient(colors: [Color(hex: 0x17130F), Color(hex: 0x060505)],
                                     center: UnitPoint(x: 0.5, y: 0.4), startRadius: 10, endRadius: size.width * 0.6))
            SpectrumGrid(range: settings.rangeDb)
            gridLabels
            SpectrumCurves(range: settings.rangeDb, showPeak: settings.peakHold)

            if !engineRunning {
                AmberText(text: "OFFLINE", size: 11, lit: false)
                    .position(x: size.width / 2, y: size.height / 2)
            }

            LinearGradient(stops: [
                .init(color: .white.opacity(0.045), location: 0),
                .init(color: .white.opacity(0.02), location: 0.42),
                .init(color: .clear, location: 0.43),
            ], startPoint: .topLeading, endPoint: UnitPoint(x: 0.6, y: 1.6))
            .allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.black.opacity(0.8), lineWidth: 8)
                    .blur(radius: 4)
                    .offset(y: 3)
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.black.opacity(0.5), lineWidth: 18)
                    .blur(radius: 9)
            }
            .mask(RoundedRectangle(cornerRadius: 8))
            .allowsHitTesting(false)
        )
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.black.opacity(0.8), lineWidth: 1))
        .shadow(color: Panel.warmLight.opacity(0.18), radius: 0, x: 0, y: 1)
    }

    private var gridLabels: some View {
        let range = settings.rangeDb
        let step = range > 90 ? 20.0 : 10.0
        let dbs = Array(stride(from: 0.0, through: -range, by: -step))
        let freqs: [(Double, String)] = [(20, "20"), (50, "50"), (100, "100"), (200, "200"), (500, "500"),
                                         (1000, "1k"), (2000, "2k"), (5000, "5k"), (10000, "10k"), (20000, "20k")]
        return ZStack(alignment: .topLeading) {
            ForEach(dbs, id: \.self) { db in
                gridText(db == 0 ? "0" : String(format: "−%.0f", -db))
                    .frame(width: 30, alignment: .trailing)
                    .position(x: Plot.left - 7 - 15, y: Plot.y(db, range: range))
            }
            ForEach(0..<freqs.count, id: \.self) { i in
                gridText(freqs[i].1).position(x: Plot.x(freqs[i].0), y: Plot.bottom + 12)
            }
            Text("dBFS")
                .font(Panel.label(6.5)).tracking(1)
                .foregroundStyle(Panel.scale.opacity(0.45))
                .fixedSize()
                .position(x: 17, y: Plot.bottom + 12)
        }
        .allowsHitTesting(false)
    }

    private func gridText(_ t: String) -> some View {
        Text(t)
            .font(Panel.label(9))
            .foregroundStyle(Panel.scale.opacity(0.55))
            .fixedSize()
    }
}

/// Printed log-frequency / dB grid
private struct SpectrumGrid: View {
    let range: Double

    var body: some View {
        Canvas { ctx, _ in
            let ink = Panel.scale
            var major = Path(), minor = Path()
            var decade = 10.0
            while decade <= 10000 {
                for m in 1...9 {
                    let f = decade * Double(m)
                    guard f >= 20, f <= 20000 else { continue }
                    let x = Plot.x(f).rounded() + 0.5
                    let isMajor = m == 1 || m == 2 || m == 5
                    var p = isMajor ? major : minor
                    p.move(to: CGPoint(x: x, y: Plot.top)); p.addLine(to: CGPoint(x: x, y: Plot.bottom))
                    if isMajor { major = p } else { minor = p }
                }
                decade *= 10
            }
            let xr = Plot.x(20000).rounded() + 0.5
            major.move(to: CGPoint(x: xr, y: Plot.top)); major.addLine(to: CGPoint(x: xr, y: Plot.bottom))
            var db = 0.0
            while db >= -range - 0.1 {
                let y = Plot.y(db, range: range).rounded() + 0.5
                let isMajor = Int(-db) % 30 == 0
                var p = isMajor ? major : minor
                p.move(to: CGPoint(x: Plot.left, y: y)); p.addLine(to: CGPoint(x: Plot.right, y: y))
                if isMajor { major = p } else { minor = p }
                db -= 10
            }
            ctx.stroke(minor, with: .color(ink.opacity(0.06)), lineWidth: 1)
            ctx.stroke(major, with: .color(ink.opacity(0.13)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// Live curve (amber, glowing, soft fill), peak hold (orange) and reference (dashed).
/// Hover shows frequency and level under the pointer; double-click restarts the averaging.
private struct SpectrumCurves: View {
    @ObservedObject private var data = SpectrumModel.shared
    let range: Double
    let showPeak: Bool
    @State private var hoverX: CGFloat?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                if let ref = data.reference {
                    ctx.stroke(path(ref), with: .color(Panel.scale.opacity(0.45)),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                if let cap = data.capture, cap.count == SpectrumModel.points {
                    let outline = path(cap)
                    var area = outline
                    area.addLine(to: CGPoint(x: Plot.right, y: Plot.bottom))
                    area.addLine(to: CGPoint(x: Plot.left, y: Plot.bottom))
                    area.closeSubpath()
                    ctx.fill(area, with: .color(Panel.ink.opacity(0.05)))
                    ctx.stroke(outline, with: .color(Panel.ink.opacity(0.75)), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
                }
                guard data.curve.count == SpectrumModel.points else { return }
                let line = path(data.curve)
                var fill = line
                fill.addLine(to: CGPoint(x: Plot.right, y: Plot.bottom))
                fill.addLine(to: CGPoint(x: Plot.left, y: Plot.bottom))
                fill.closeSubpath()
                ctx.fill(fill, with: .linearGradient(Gradient(colors: [Panel.amber.opacity(0.30), Panel.amber.opacity(0.02)]),
                                                     startPoint: CGPoint(x: 0, y: Plot.top),
                                                     endPoint: CGPoint(x: 0, y: Plot.bottom)))
                if showPeak, data.peak.count == SpectrumModel.points {
                    ctx.stroke(path(data.peak), with: .color(Panel.orange.opacity(0.55)), lineWidth: 1)
                }
                ctx.drawLayer { glow in
                    glow.addFilter(.blur(radius: 3))
                    glow.stroke(line, with: .color(Panel.amber.opacity(0.7)), lineWidth: 2)
                }
                ctx.stroke(line, with: .color(Panel.amber), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))

                if let hx = hoverX {
                    var cross = Path()
                    cross.move(to: CGPoint(x: hx, y: Plot.top)); cross.addLine(to: CGPoint(x: hx, y: Plot.bottom))
                    ctx.stroke(cross, with: .color(Panel.amber.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
            }
            .allowsHitTesting(false)

            readout
                .position(x: Plot.right - 80, y: Plot.top + 12)
            legend
                .position(x: Plot.right - 56, y: Plot.top + 40)
        }
        .frame(width: SpectrumWindowView.screenSize.width, height: SpectrumWindowView.screenSize.height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                hoverX = p.x >= Plot.left && p.x <= Plot.right ? p.x : nil
            case .ended:
                hoverX = nil
            }
        }
        .onTapGesture(count: 2) { SpectrumModel.shared.restart() }
        .help("Double-click to restart the averaging and peak hold")
    }

    private func path(_ values: [Float]) -> Path {
        var p = Path()
        let n = values.count
        guard n > 1 else { return p }
        for i in 0..<n {
            let x = Plot.left + (Plot.right - Plot.left) * CGFloat(i) / CGFloat(n - 1)
            let pt = CGPoint(x: x, y: Plot.y(Double(values[i]), range: range))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }

    @ViewBuilder
    private var readout: some View {
        if let hx = hoverX, data.curve.count == SpectrumModel.points {
            let f = Plot.freq(hx)
            let i = min(max(Int(((hx - Plot.left) / (Plot.right - Plot.left) * CGFloat(SpectrumModel.points - 1)).rounded()), 0),
                        SpectrumModel.points - 1)
            let v = data.curve[i]
            HStack(spacing: 14) {
                AmberText(text: f < 1000 ? String(format: "%.0f Hz", f)
                                         : String(format: f < 10000 ? "%.2f kHz" : "%.1f kHz", f / 1000), size: 11)
                AmberText(text: v > -199 ? String(format: "%.1f dB", v) : "–– dB", size: 11)
            }
            .frame(width: 160, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var legend: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if showPeak {
                legendRow("PEAK") { Rectangle().fill(Panel.orange.opacity(0.7)).frame(width: 14, height: 1.5) }
            }
            if data.capture != nil || data.captureRecording {
                legendRow(captureLegend, color: data.captureRecording ? Panel.red.opacity(0.85) : nil) {
                    Rectangle().fill(Panel.ink.opacity(0.75)).frame(width: 14, height: 1.2)
                }
            }
            if data.reference != nil {
                legendRow("REF") {
                    Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 14, y: 0)) }
                        .stroke(Panel.scale.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .frame(width: 14, height: 1)
                }
            }
        }
        .frame(width: 120, alignment: .trailing)
        .allowsHitTesting(false)
    }

    private var captureLegend: String {
        let t = String(format: "%.1f s", data.captureSeconds)
        return data.captureRecording ? "● REC \(t)" : "CAPTURE \(t)"
    }

    private func legendRow<S: View>(_ t: String, color: Color? = nil, @ViewBuilder swatch: () -> S) -> some View {
        HStack(spacing: 6) {
            swatch()
            Text(t).font(Panel.label(6.5)).tracking(1).foregroundStyle(color ?? Panel.scale.opacity(0.45)).fixedSize()
        }
    }
}
