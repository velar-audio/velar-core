// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI
import AppKit
import QuartzCore
import CEngine

// MARK: - Data

/// Reads the goniometer tap of the engine at 60 Hz while the window is open.
///
/// Display convention (as on RTW / DK meters): vertical = M = (L+R)/√2, horizontal = S = (R−L)/√2.
/// Mono lies on the vertical axis, a left-only signal on the "L" diagonal, a right-only signal
/// on the "R" diagonal, an out-of-phase signal on the horizontal axis.
///
/// Auto-scaling: the trace is normalised to the recent peak (instant attack, 1.5 s release,
/// max. +30 dB), so quiet material is still readable. Levels are read on the main meter.
final class GonioModel: ObservableObject {
    static let shared = GonioModel()

    /// Points of the last frames, newest first (phosphor afterglow). Unit circle = display radius.
    @Published private(set) var trails: [[CGPoint]] = []
    /// Separate object, so the LED row only redraws when the correlation changes
    let correlation = CorrelationState()

    static let persistence = 5                  // frames of afterglow
    static let maxPoints = 2048                 // points per frame (decimated above)
    private static let maxFrames = 16384        // read per tick (192 kHz at 60 Hz ≈ 3200)
    private static let release = 1.5            // s, auto-scaling release
    private static let target = 0.85            // peak lands at 85 % of the radius
    private static let minGain = 0.25
    private static let maxGain = 31.6           // +30 dB
    private static let invSqrt2 = 1.0 / 2.0.squareRoot()

    private var buffer = [Float](repeating: 0, count: 2 * 16384)
    private var envelope = 0.0
    private var lastTime = CACurrentMediaTime()
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        vc_scope_set_source(AppModel.shared.gonioPost ? 1 : 0)
        vc_scope_enable(1)
        envelope = 0
        lastTime = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)       // keeps running while the window is dragged
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        vc_scope_enable(0)
        trails = []
        correlation.update(value: 0, valid: false)
    }

    /// Source changed (PRE ↔ POST): start the trace and the auto-scaling afresh.
    func clearTrace() {
        envelope = 0
        if !trails.isEmpty { trails = [] }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTime, 0.25)
        lastTime = now

        let frames = Int(buffer.withUnsafeMutableBufferPointer { p in
            vc_scope_read(p.baseAddress, Int32(Self.maxFrames))
        })

        var points: [CGPoint] = []
        var peak2 = 0.0
        for i in 0..<frames {
            let l = Double(buffer[2 * i]), r = Double(buffer[2 * i + 1])
            peak2 = max(peak2, l * l + r * r)
        }
        if peak2 > 1e-9 {          // above about −90 dBFS; silence leaves the screen dark (no dot in the centre)
            // Peak radius √(L²+R²) of this frame → auto-scaling
            envelope = max(peak2.squareRoot(), envelope * exp(-dt / Self.release))
            let gain = min(Self.maxGain, max(Self.minGain, Self.target / max(envelope, 1e-9)))
            let k = gain * Self.invSqrt2

            let step = max(1, (frames + Self.maxPoints - 1) / Self.maxPoints)
            points.reserveCapacity(frames / step + 1)
            var i = 0
            while i < frames {
                let l = Double(buffer[2 * i]), r = Double(buffer[2 * i + 1])
                points.append(CGPoint(x: (r - l) * k, y: (l + r) * k))
                i += step
            }
        } else {
            envelope *= exp(-dt / Self.release)
        }

        if !(points.isEmpty && trails.allSatisfy(\.isEmpty)) {
            var t = trails
            t.insert(points, at: 0)
            if t.count > Self.persistence { t.removeLast(t.count - Self.persistence) }
            trails = t
        }

        var valid: Int32 = 0
        let c = Double(vc_scope_correlation(&valid))
        correlation.update(value: c, valid: valid == 1)
    }
}

/// Degree of phase correlation, integrated over 0.3 s in the engine.
final class CorrelationState: ObservableObject {
    @Published private(set) var value: Double = 0        // −1 … +1
    @Published private(set) var valid = false            // false = silence / window closed / engine stopped

    func update(value v: Double, valid ok: Bool) {
        if ok != valid { valid = ok }
        if abs(v - value) > 0.002 { value = v }
    }
}

// MARK: - Window

/// Separate frameless window in the same printed material as the main panel:
/// goniometer screen in a raised step, correlation meter below, PRE / POST slide switch.
/// Faceplate grid (360 × 520 pt): title y 28 · screen frame y 70–388 · correlation y 408–452 · switch y 493.
struct GonioWindowView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var windowBox = WindowBox()
    @State private var dragStart: DragStart?

    private struct DragStart {
        let mouse: NSPoint
        let origin: NSPoint
    }

    /// Whole device at 100 % (bezel 10 pt around the faceplate); own size 25 / 50 / 75 / 100 % (SIZE, top right).
    static let deviceSize = CGSize(width: 380, height: 540)
    private let bezelRadius: CGFloat = 14
    private let W: CGFloat = 360, H: CGFloat = 520
    private var cx: CGFloat { W / 2 }

    static let screen: CGFloat = 300
    private let frameTop: CGFloat = 70
    private var frameSide: CGFloat { Self.screen + 18 }

    var body: some View {
        let k = model.gonioScale
        let w = Self.deviceSize.width * k, h = Self.deviceSize.height * k
        return device
            .scaleEffect(k, anchor: .topLeading)
            .frame(width: w, height: h, alignment: .topLeading)
            .frame(width: w, height: max(1, h - windowBox.topInset), alignment: .top)
            .background(FramelessWindow(box: windowBox))
            .gesture(windowDrag)
            .ignoresSafeArea()
            .clearWindowBackground()
            // Runs only while the window can be seen – closed, minimized, covered or hidden = no CPU
            .onChange(of: windowBox.isVisible) { visible in
                if visible { GonioModel.shared.start() } else { GonioModel.shared.stop() }
            }
            .onAppear { if windowBox.isVisible { GonioModel.shared.start() } }
            .onDisappear { GonioModel.shared.stop() }
            .contextMenu { WindowSizeMenu(scale: $model.gonioScale, scales: AppModel.uiScales) }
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

            RecessedRoundButton(systemImage: "xmark", help: "Close the goniometer", diameter: 18) {
                windowBox.window?.close()
            }
            .position(x: 28, y: 28)
            RecessedRoundButton(systemImage: "minus", help: "Minimize", diameter: 18) {
                windowBox.window?.miniaturize(nil)
            }
            .position(x: 52, y: 28)

            Engraved(text: "Goniometer", font: .custom("AvenirNext-Bold", size: 16), tracking: 1.5, paintFilled: true)
                .position(x: cx, y: 28)

            // Window size (top right; no SIZE label – the narrow plate has no room for it next to the title)
            ScaleSelector(scale: $model.gonioScale, scales: AppModel.uiScales, baseSize: Self.deviceSize)
                .frame(width: 52, height: 20)
                .position(x: W - 48, y: 28)

            GrooveH(length: W - 48).position(x: cx, y: 55)
            GrooveH(length: W - 48).position(x: cx, y: H - 53)

            // Screen in a raised step of the plate (same construction as the analog meter)
            RaisedStep(cornerRadius: 12)
                .frame(width: frameSide, height: frameSide)
                .position(x: cx, y: frameTop + frameSide / 2)
            GonioScreen(engineRunning: model.engineRunning)
                .position(x: cx, y: frameTop + frameSide / 2)
                .help("Goniometer: vertical = mono (M), horizontal = side (S), diagonals = left / right only. "
                      + "Auto-scaled – read the level on the main meter.")

            // Correlation meter
            let barY = frameTop + frameSide + 44
            PrintedLabel(text: "CORRELATION", size: 9).position(x: cx, y: frameTop + frameSide + 20)
            CorrelationBar()
                .frame(width: CorrelationBar.width, height: CorrelationBar.height)
                .position(x: cx, y: barY)
                .help("Phase correlation: +1 = mono, 0 = wide / unrelated, −1 = out of phase (cancels when summed to mono)")
            ForEach(0..<CorrelationBar.scale.count, id: \.self) { i in
                let mark = CorrelationBar.scale[i]
                Text(mark.label)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Panel.scale.opacity(0.6))
                    .fixedSize()
                    .position(x: cx + CorrelationBar.x(mark.value) - CorrelationBar.width / 2,
                              y: barY + CorrelationBar.height / 2 + 10)
            }

            sourceSwitch.position(x: cx, y: H - 27)
        }
    }

    /// Brushed aluminium slide switch: left = PRE, right = POST. Labels are clickable.
    private var sourceSwitch: some View {
        ZStack {
            PrintedLabel(text: "PRE", size: 9)
                .onTapGesture { model.gonioPost = false }
                .offset(x: -54)
            AluSlideSwitch(isOn: $model.gonioPost,
                           help: "PRE: incoming signal before any processing (like the meter) · "
                               + "POST: after room correction, mono and filters (what the speakers get)")
            PrintedLabel(text: "POST", size: 9)
                .onTapGesture { model.gonioPost = true }
                .offset(x: 56)
        }
        .frame(width: 180, height: 20)
    }
}

// MARK: - Screen

private struct GonioScreen: View {
    let engineRunning: Bool
    private let size = GonioWindowView.screen
    private var radius: CGFloat { size * 0.46 }

    var body: some View {
        let m = size / 2, r = radius, d = r / 2.0.squareRoot()
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(RadialGradient(colors: [Color(hex: 0x17130F), Color(hex: 0x060505)],
                                     center: UnitPoint(x: 0.5, y: 0.45), startRadius: 10, endRadius: size * 0.75))
            GonioGraticule(radius: r)

            Group {
                axisLabel("L").position(x: m - d - 6, y: m - d - 7)
                axisLabel("R").position(x: m + d + 6, y: m - d - 7)
                axisLabel("M").position(x: m, y: m - r - 8)
                axisLabel("S").position(x: m - r - 7, y: m)
                axisLabel("S").position(x: m + r + 7, y: m)
                Text("AUTO")
                    .font(Panel.label(6.5)).tracking(1)
                    .foregroundStyle(Panel.scale.opacity(0.55))
                    .fixedSize()
                    .position(x: size - 26, y: size - 12)
            }

            GonioTrace(radius: r)

            if !engineRunning {
                AmberText(text: "OFFLINE", size: 11, lit: false)
                    .position(x: m, y: m + 24)
            }

            // Glass reflection
            LinearGradient(stops: [
                .init(color: .white.opacity(0.05), location: 0),
                .init(color: .white.opacity(0.022), location: 0.42),
                .init(color: .clear, location: 0.43),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            .allowsHitTesting(false)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(   // depth of the window behind the frame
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

    private func axisLabel(_ t: String) -> some View {
        Text(t)
            .font(Panel.label(9)).tracking(1)
            .foregroundStyle(Panel.scale.opacity(0.55))
            .fixedSize()
    }
}

/// Printed graticule: L / R diagonals, M / S axes with ticks, two rings.
private struct GonioGraticule: View {
    let radius: CGFloat

    var body: some View {
        Canvas { ctx, size in
            let m = size.width / 2, r = radius, d = r / 2.0.squareRoot()
            let ink = Panel.scale

            var diag = Path()
            diag.move(to: CGPoint(x: m - d, y: m - d)); diag.addLine(to: CGPoint(x: m + d, y: m + d))
            diag.move(to: CGPoint(x: m + d, y: m - d)); diag.addLine(to: CGPoint(x: m - d, y: m + d))
            ctx.stroke(diag, with: .color(ink.opacity(0.20)), lineWidth: 1)

            var ms = Path()
            ms.move(to: CGPoint(x: m, y: m - r)); ms.addLine(to: CGPoint(x: m, y: m + r))
            ms.move(to: CGPoint(x: m - r, y: m)); ms.addLine(to: CGPoint(x: m + r, y: m))
            ctx.stroke(ms, with: .color(ink.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))

            ctx.stroke(Path(ellipseIn: CGRect(x: m - r, y: m - r, width: 2 * r, height: 2 * r)),
                       with: .color(ink.opacity(0.10)), lineWidth: 1)
            ctx.stroke(Path(ellipseIn: CGRect(x: m - r / 2, y: m - r / 2, width: r, height: r)),
                       with: .color(ink.opacity(0.07)), lineWidth: 1)

            var ticks = Path()
            for i in 1..<10 where i != 5 {
                let t = r * CGFloat(i) / 10
                for s in [-1.0, 1.0] as [CGFloat] {
                    ticks.move(to: CGPoint(x: m - 3, y: m + s * t)); ticks.addLine(to: CGPoint(x: m + 3, y: m + s * t))
                    ticks.move(to: CGPoint(x: m + s * t, y: m - 3)); ticks.addLine(to: CGPoint(x: m + s * t, y: m + 3))
                }
            }
            ctx.stroke(ticks, with: .color(ink.opacity(0.16)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// Amber phosphor trace with afterglow: the newest frame glows, older frames fade out.
private struct GonioTrace: View {
    @ObservedObject private var gonio = GonioModel.shared
    let radius: CGFloat

    private static let alphas: [Double] = [0.55, 0.30, 0.17, 0.09, 0.05]

    var body: some View {
        Canvas { ctx, size in
            let m = size.width / 2
            ctx.blendMode = .plusLighter
            for (age, points) in gonio.trails.enumerated().reversed() {
                guard age < Self.alphas.count, !points.isEmpty else { continue }
                var dots = Path()
                for q in points {
                    dots.addRect(CGRect(x: m + q.x * radius - 0.6, y: m - q.y * radius - 0.6, width: 1.2, height: 1.2))
                }
                if age == 0 {
                    ctx.drawLayer { glow in
                        glow.addFilter(.blur(radius: 2))
                        glow.fill(dots, with: .color(Panel.amber.opacity(0.45)))
                    }
                }
                ctx.fill(dots, with: .color(Panel.amber.opacity(Self.alphas[age])))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Correlation meter

/// Row of 21 LEDs from −1 to +1 behind an amber window. The lit point moves smoothly
/// between two neighbouring LEDs; the negative half lights orange.
struct CorrelationBar: View {
    @ObservedObject private var corr = GonioModel.shared.correlation

    static let width: CGFloat = 300
    static let height: CGFloat = 20
    static let count = 21
    static let scale: [(value: Double, label: String)] = [(-1, "−1"), (-0.5, "−½"), (0, "0"), (0.5, "+½"), (1, "+1")]

    /// x position of a value inside the window
    static func x(_ value: Double) -> CGFloat { 10 + (width - 20) * CGFloat((value + 1) / 2) }

    var body: some View {
        AmberWindow(cornerRadius: 6) {
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Panel.scale.opacity(0.18))
                    .frame(width: 1, height: 16)
                    .position(x: Self.x(0), y: Self.height / 2)
                ForEach(0..<Self.count, id: \.self) { i in
                    led(i).position(x: Self.x(value(i)), y: Self.height / 2)
                }
            }
            .frame(width: Self.width, height: Self.height)
        }
    }

    private func value(_ i: Int) -> Double { -1 + 2 * Double(i) / Double(Self.count - 1) }

    private func level(_ i: Int) -> Double {
        guard corr.valid else { return 0 }
        let steps = abs(value(i) - corr.value) * Double(Self.count - 1) / 2
        return max(0, 1 - steps)
    }

    private func led(_ i: Int) -> some View {
        let lit = level(i)
        let color = i < (Self.count - 1) / 2 ? Panel.orange : Panel.amber
        return ZStack {
            RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x2A1F12))
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .shadow(color: color.opacity(0.7), radius: 4)
                .opacity(lit)
        }
        .frame(width: 9, height: 8)
    }
}
