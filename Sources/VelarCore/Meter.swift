// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI
import QuartzCore
import CEngine

/// Peak scale of the analog meter (-20 … +3 dBFS), spaced like a classic VU scale.
enum MeterScale {
    static let minDB = -20.0
    static let maxDB = 3.0
    static let sweep = 42.0 * Double.pi / 180      // ± needle travel

    private static func amp(_ d: Double) -> Double { pow(10, d / 20) }

    /// 0 = left stop, 1 = +3 dB
    static func position(_ dB: Double) -> Double {
        let p = (amp(dB) - amp(minDB)) / (amp(maxDB) - amp(minDB))
        return min(max(p, 0), 1.03)
    }

    /// needle angle in radians, 0 = straight up, positive = clockwise
    static func angle(_ dB: Double) -> Double { angle(position: position(dB)) }
    static func angle(position p: Double) -> Double { -sweep + 2 * sweep * p }
}

/// Loudness scale of the meter in LUFS mode: -36 … -6 LUFS, linear in LU.
enum LoudnessScale {
    static let minLU = -36.0
    static let maxLU = -6.0
    static func position(_ lufs: Double) -> Double { min(max((lufs - minLU) / (maxLU - minLU), 0), 1.03) }
    static func angle(_ lufs: Double) -> Double { MeterScale.angle(position: position(lufs)) }
}

/// Reads the meters at 30 Hz. Measuring point: the unprocessed input (before level,
/// convolution and all filters), so processing never changes what the meter shows.
///
/// Ballistics like a peak programme meter: the needle rises instantly to every peak
/// (no peak between two readings is lost – the engine keeps the maximum),
/// and falls back by 20 dB in 1.7 s. The OVER lamp lights at ≥ -0.1 dBFS and holds for 1.5 s.
final class MeterModel: ObservableObject {
    static let shared = MeterModel()

    @Published private(set) var needle: Double = 0      // scale position 0…1
    @Published private(set) var over = false
    @Published private(set) var lufs: Float = -.infinity          // integrated loudness
    @Published private(set) var lufsSeconds: Float = 0
    /// BlackHole muted / at 0 %: nothing to measure, the measurement is paused
    @Published private(set) var paused = false
    /// System volume applied by BlackHole (dB) – compensated for the meter; nil = no volume control
    @Published private(set) var inputVolumeDb: Float?

    private var displayDB: Double = -60
    private var overUntil: CFTimeInterval = 0
    private var lastTime: CFTimeInterval = CACurrentMediaTime()
    private var timer: Timer?
    private var consumers = Set<String>()

    static let fallbackDBPerSecond = 20.0 / 1.7
    static let overThreshold: Float = -0.1

    /// The meter only runs while a window shows it (main window visible, settings open).
    /// The loudness measurement itself runs in the engine all the time.
    func setConsumer(_ id: String, active: Bool) {
        if active { consumers.insert(id) } else { consumers.remove(id) }
        if consumers.isEmpty { stop() } else { start() }
    }

    private func start() {
        guard timer == nil else { return }
        lastTime = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)       // keeps running while a fader is dragged
        timer = t
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        var p: Float = 0
        vc_engine_input_stats(&p)                     // input: what the meter shows (as at 100 % volume)

        let isPaused = vc_engine_measure_paused() == 1
        if isPaused != paused { paused = isPaused }
        let vol: Float? = vc_engine_input_has_volume() == 1 ? vc_engine_input_volume_db() : nil
        if vol != inputVolumeDb { inputVolumeDb = vol }

        let now = CACurrentMediaTime()
        let dt = min(now - lastTime, 0.25)
        lastTime = now

        let peakDB = Double(p)
        if peakDB >= displayDB {
            displayDB = peakDB                                            // instant attack
        } else {
            displayDB = max(peakDB, displayDB - Self.fallbackDBPerSecond * dt)
        }
        displayDB = max(displayDB, -60)

        if p >= Self.overThreshold { overUntil = now + 1.5 }
        let isOver = now < overUntil
        if isOver != over { over = isOver }

        let pos: Double
        if AppModel.shared.meterMode == .lufsI {
            let i = vc_loudness_integrated()
            if i.isFinite != lufs.isFinite || (i.isFinite && abs(i - lufs) > 0.01) { lufs = i }
            let sec = vc_loudness_seconds()
            if Int(sec) != Int(lufsSeconds) { lufsSeconds = sec }
            pos = i.isFinite ? LoudnessScale.position(Double(i)) : 0
        } else {
            pos = MeterScale.position(displayDB)
        }
        if abs(pos - needle) > 0.0005 { needle = pos }
    }

}

/// Output peak and dropouts for the settings window – a small object of its own, so these values
/// (they change all the time while music plays) redraw only the views that show them.
final class EngineStats: ObservableObject {
    static let shared = EngineStats()
    @Published private(set) var peakDb: Float = -180      // highest output sample peak since the last poll
    @Published private(set) var dropouts = 0
    /// Clock difference BlackHole ↔ output device (ppm, + = BlackHole faster) and whether it is locked
    @Published private(set) var clockPpm: Double = 0
    @Published private(set) var clockLocked = false

    func poll() {
        var d: Int32 = 0
        var p: Float = 0
        vc_engine_stats(&d, &p)
        if Int(d) != dropouts { dropouts = Int(d) }
        if abs(p - peakDb) > 0.05 { peakDb = p }
        var locked: Int32 = 0
        let ppm = (Double(vc_engine_clock_ppm(&locked)) * 10).rounded() / 10
        if ppm != clockPpm { clockPpm = ppm }
        if (locked != 0) != clockLocked { clockLocked = locked != 0 }
    }
}

struct NeedleShape: Shape {
    var angle: Double
    let pivot: CGPoint
    let length: CGFloat

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: pivot)
        p.addLine(to: CGPoint(x: pivot.x + length * CGFloat(sin(angle)), y: pivot.y - length * CGFloat(cos(angle))))
        return p
    }
}

/// Backlit moving-coil style meter behind glass, in a printed frame.
struct AnalogMeter: View {
    @ObservedObject private var meter = MeterModel.shared
    @EnvironmentObject var model: AppModel

    static let frameSize = CGSize(width: 286, height: 184)      // window + switch strip below
    static let size = CGSize(width: 268, height: 140)            // visible face
    static let border: CGFloat = 9
    fileprivate static let radius: CGFloat = 136
    fileprivate static var pivot: CGPoint { CGPoint(x: size.width / 2, y: size.height + 38) }

    var body: some View {
        ZStack(alignment: .top) {
            // Raised step of the faceplate itself (no own fill): the print layers and the warm
            // light of the plate run straight through it – only its edges and a short soft
            // shadow outside show that it stands slightly proud of the surface.
            RaisedStep(cornerRadius: 12)
                .frame(width: Self.frameSize.width, height: Self.frameSize.height)

            VStack(spacing: 0) {
                instrument
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { if model.meterMode == .lufsI { model.resetLoudness() } }
                    .help(model.meterMode == .lufsI
                          ? "Integrated loudness (ITU-R BS.1770-4 / EBU R128) of the incoming signal, measured before any processing. Double-click or ↺ to reset."
                          : "Sample peak of the incoming signal in dBFS, measured before any processing (0 dBFS = digital full scale)")
                modeSwitch
                    .frame(height: Self.frameSize.height - Self.size.height - Self.border)
            }
            .padding(.top, Self.border)
        }
        .frame(width: Self.frameSize.width, height: Self.frameSize.height)
        .contextMenu {
            Picker("Meter", selection: $model.meterMode) {
                ForEach(MeterMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Reset Integrated Loudness") { model.resetLoudness() }
                .disabled(model.meterMode != .lufsI)
        }
    }

    /// Brushed aluminium slide switch in the frame: left = dBFS, right = LUFS-I. Labels are clickable.
    private var modeSwitch: some View {
        ZStack {
            PrintedLabel(text: "dBFS", size: 9)
                .onTapGesture { model.meterMode = .dbfs }
                .offset(x: -58)
            AluSlideSwitch(isOn: Binding(get: { model.meterMode == .lufsI },
                                         set: { model.meterMode = $0 ? .lufsI : .dbfs }),
                           help: "Meter: dBFS (sample peak) ↔ LUFS-I (integrated loudness)")
            PrintedLabel(text: "LUFS-I", size: 9)
                .onTapGesture { model.meterMode = .lufsI }
                .offset(x: 60)
            AluPushButton(systemImage: "arrow.counterclockwise",
                          help: "Reset the LUFS-I measurement (time back to 00:00)") {
                model.resetLoudness()
            }
            .offset(x: 97)
        }
        .frame(maxWidth: .infinity)
    }

    private var timeText: String {
        if meter.paused { return "PAUSED" }
        let t = Int(meter.lufsSeconds)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60)
                         : String(format: "%02d:%02d", t / 60, t % 60)
    }
    private var lufsText: String {
        meter.lufs.isFinite ? String(format: "%.1f LUFS", meter.lufs) : "–– LUFS"
    }

    private var instrument: some View {
        let w = Self.size.width, h = Self.size.height
        let angle = MeterScale.angle(position: meter.needle)
        return ZStack {
            // Warm backlit scale paper, lamp hidden behind the lower cover
            Rectangle()
                .fill(EllipticalGradient(stops: [
                    .init(color: Color(hex: 0xE9C68A), location: 0),
                    .init(color: Color(hex: 0xC79B5C), location: 0.38),
                    .init(color: Color(hex: 0x8C6536), location: 0.72),
                    .init(color: Color(hex: 0x4E3820), location: 1),
                ], center: UnitPoint(x: 0.5, y: 1.08), startRadiusFraction: 0, endRadiusFraction: 0.95))
            PaperGrain()
            MeterScaleCanvas(mode: model.meterMode)

            OverLamp(on: meter.over)
                .position(x: w - 24, y: 22)

            // Needle shadow on the paper, then the needle
            NeedleShape(angle: angle, pivot: Self.pivot, length: Self.radius + 8)
                .stroke(Color.black.opacity(0.35), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .blur(radius: 1.1)
                .offset(x: 2, y: 1.5)
            NeedleShape(angle: angle, pivot: Self.pivot, length: Self.radius + 8)
                .stroke(Color(hex: 0x15100C), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))

            // Lower cover with zero-adjust screw
            VStack(spacing: 0) {
                Spacer()
                Rectangle().fill(Panel.warmLight.opacity(0.10)).frame(height: 1)
                Rectangle().fill(Color(hex: 0x0D0C0B)).frame(height: 16)
                    .overlay(ZeroAdjustScrew())
                    .overlay(
                        HStack {
                            AmberText(text: timeText, size: 9).opacity(0.55)
                            Spacer()
                            AmberText(text: lufsText, size: 10, lit: meter.lufs.isFinite)
                        }
                        .padding(.horizontal, 12)
                        .opacity(model.meterMode == .lufsI ? 1 : 0)
                    )
            }

            // Glass reflection
            LinearGradient(stops: [
                .init(color: .white.opacity(0.10), location: 0),
                .init(color: .white.opacity(0.05), location: 0.42),
                .init(color: .clear, location: 0.43),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            .allowsHitTesting(false)
        }
        .animation(.linear(duration: 1.0 / 30.0), value: meter.needle)
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(   // depth of the window behind the frame
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.black.opacity(0.75), lineWidth: 8)
                    .blur(radius: 4)
                    .offset(y: 3)
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.black.opacity(0.45), lineWidth: 14)
                    .blur(radius: 8)
            }
            .mask(RoundedRectangle(cornerRadius: 6))
            .allowsHitTesting(false)
        )
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.black.opacity(0.8), lineWidth: 1))
        .shadow(color: Panel.warmLight.opacity(0.18), radius: 0, x: 0, y: 1)
    }

    // MARK: Parts

    private struct PaperGrain: View {
        var body: some View {
            Canvas { ctx, size in
                var seed: UInt64 = 0x51F1_5EED_0BAD_CAFE
                func rnd() -> CGFloat {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    return CGFloat(seed >> 33) / CGFloat(1 << 31)
                }
                for _ in 0..<3500 {
                    let r = CGRect(x: rnd() * size.width, y: rnd() * size.height, width: 1, height: 1)
                    ctx.fill(Path(r), with: .color(Color(hex: 0x331F0D).opacity(Double(rnd()) * 0.12)))
                }
            }
            .allowsHitTesting(false)
        }
    }

    private struct OverLamp: View {
        let on: Bool
        var body: some View {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(Color(hex: 0x3A0E08))
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.5), lineWidth: 0.8))
                    Circle().fill(Color.white.opacity(0.18)).frame(width: 2.4, height: 2.4).offset(x: -1.2, y: -1.2)
                    Circle()
                        .fill(RadialGradient(colors: [Color(hex: 0xFFD9D2), Panel.red, Color(hex: 0xB52B1E)],
                                             center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: 6))
                        .shadow(color: Panel.red.opacity(0.9), radius: 3)
                        .shadow(color: Panel.red.opacity(0.4), radius: 9)
                        .opacity(on ? 1 : 0)
                }
                .frame(width: 8.4, height: 8.4)
                Text("OVER")
                    .font(.custom("AvenirNext-Bold", size: 6.5)).tracking(1.2)
                    .foregroundStyle(Panel.meterInk.opacity(0.8))
            }
            .offset(y: 4)
            .animation(.easeOut(duration: 0.08), value: on)
        }
    }

    private struct ZeroAdjustScrew: View {
        var body: some View {
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(hex: 0x5D5650), Color(hex: 0x1A1816)],
                                             center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: 5))
                Rectangle().fill(Color(hex: 0x080707)).frame(width: 6.4, height: 1.2).rotationEffect(.degrees(-25))
            }
            .frame(width: 9, height: 9)
        }
    }

    /// Printed scale – static per mode.
    private struct MeterScaleCanvas: View {
        let mode: MeterMode
        var body: some View {
            if mode == .lufsI { lufsScale } else { dbfsScale }
        }

        private var lufsScale: some View {
            Canvas { ctx, size in
                let pivot = AnalogMeter.pivot
                let R = AnalogMeter.radius
                let ink = Panel.meterInk, refInk = Color(hex: 0x2F5A3A)
                func pt(_ a: Double, _ r: CGFloat) -> CGPoint {
                    CGPoint(x: pivot.x + r * CGFloat(sin(a)), y: pivot.y - r * CGFloat(cos(a)))
                }
                func arc(from l0: Double, to l1: Double, r: CGFloat) -> Path {
                    var p = Path()
                    let a0 = LoudnessScale.angle(l0), a1 = LoudnessScale.angle(l1)
                    for i in 0...60 {
                        let a = a0 + (a1 - a0) * Double(i) / 60
                        if i == 0 { p.move(to: pt(a, r)) } else { p.addLine(to: pt(a, r)) }
                    }
                    return p
                }
                ctx.stroke(arc(from: -36, to: -6, r: R - 1), with: .color(ink), lineWidth: 1)
                ctx.stroke(arc(from: -36, to: -6, r: R - 13), with: .color(ink.opacity(0.7)), lineWidth: 0.6)

                for l in -36 ... -6 {
                    let isMajor = l % 6 == 0
                    let isEven = l % 2 == 0
                    let a = LoudnessScale.angle(Double(l))
                    var tick = Path()
                    tick.move(to: pt(a, R - (isMajor ? 10 : isEven ? 5 : 3)))
                    tick.addLine(to: pt(a, R + (isMajor ? 5 : isEven ? 2 : 0)))
                    ctx.stroke(tick, with: .color(ink), lineWidth: isMajor ? 1.4 : 0.8)
                    if isMajor {
                        let t = ctx.resolve(Text("\(l)").font(.custom("AvenirNext-DemiBold", size: 10)).foregroundColor(ink))
                        ctx.draw(t, at: pt(a, R + 15), anchor: .center)
                    }
                }
                // reference loudness: EBU R128 broadcast (-23) and streaming (-14)
                for (l, name) in [(-23.0, "R128"), (-14.0, "STREAM")] {
                    let a = LoudnessScale.angle(l)
                    var tri = Path()
                    tri.move(to: pt(a, R - 16))
                    tri.addLine(to: pt(a - 0.018, R - 22))
                    tri.addLine(to: pt(a + 0.018, R - 22))
                    tri.closeSubpath()
                    ctx.fill(tri, with: .color(refInk))
                    let t = ctx.resolve(Text(name).font(.custom("AvenirNext-Bold", size: 5.5)).tracking(0.6).foregroundColor(refInk))
                    ctx.draw(t, at: pt(a, R - 29), anchor: .center)
                }

                let unit = ctx.resolve(Text("LUFS").font(.custom("AvenirNext-Bold", size: 15)).tracking(1.5)
                    .foregroundColor(ink.opacity(0.88)))
                ctx.draw(unit, at: CGPoint(x: size.width / 2, y: size.height - 41), anchor: .center)
                let sub = ctx.resolve(Text("INTEGRATED").font(.custom("AvenirNext-DemiBold", size: 6.5)).tracking(2)
                    .foregroundColor(ink.opacity(0.7)))
                ctx.draw(sub, at: CGPoint(x: size.width / 2, y: size.height - 26), anchor: .center)
            }
            .allowsHitTesting(false)
        }

        private var dbfsScale: some View {
            Canvas { ctx, size in
                let pivot = AnalogMeter.pivot
                let R = AnalogMeter.radius
                let ink = Panel.meterInk, red = Panel.meterRed
                func pt(_ a: Double, _ r: CGFloat) -> CGPoint {
                    CGPoint(x: pivot.x + r * CGFloat(sin(a)), y: pivot.y - r * CGFloat(cos(a)))
                }
                func arc(from d0: Double, to d1: Double, r: CGFloat) -> Path {
                    var p = Path()
                    let a0 = MeterScale.angle(d0), a1 = MeterScale.angle(d1)
                    for i in 0...60 {
                        let a = a0 + (a1 - a0) * Double(i) / 60
                        if i == 0 { p.move(to: pt(a, r)) } else { p.addLine(to: pt(a, r)) }
                    }
                    return p
                }

                ctx.stroke(arc(from: 0, to: 3, r: R + 1.5), with: .color(red.opacity(0.9)), lineWidth: 6)
                ctx.stroke(arc(from: -20, to: 3, r: R - 1), with: .color(ink), lineWidth: 1)
                ctx.stroke(arc(from: -20, to: 3, r: R - 13), with: .color(ink.opacity(0.7)), lineWidth: 0.6)

                let majors: [Double] = [-20, -10, -5, -3, 0, 3]
                let all: [Double] = [-20, -15, -10, -9, -8, -7, -6, -5, -4, -3, -2, -1, 0, 1, 2, 3]
                for d in all {
                    let isMajor = majors.contains(d)
                    let a = MeterScale.angle(d)
                    var tick = Path()
                    tick.move(to: pt(a, R - (isMajor ? 10 : 5)))
                    tick.addLine(to: pt(a, R + (isMajor ? 5 : 2)))
                    ctx.stroke(tick, with: .color(d > 0 ? red : ink), lineWidth: isMajor ? 1.4 : 0.9)
                    if isMajor {
                        let label = d > 0 ? "+\(Int(d))" : "\(Int(d))"
                        let t = ctx.resolve(Text(label)
                            .font(.custom("AvenirNext-DemiBold", size: 10))
                            .foregroundColor(d > 0 ? red : ink))
                        ctx.draw(t, at: pt(a, R + 15), anchor: .center)
                    }
                }
                // 1 dB dots on the inner arc
                for d in stride(from: -20.0, through: 3.0, by: 1.0) {
                    let c = pt(MeterScale.angle(d), R - 13)
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 0.9, y: c.y - 0.9, width: 1.8, height: 1.8)),
                             with: .color((d > 0 ? red : ink).opacity(0.75)))
                }

                let unit = ctx.resolve(Text("dBFS").font(.custom("AvenirNext-Bold", size: 15)).tracking(1.5)
                    .foregroundColor(ink.opacity(0.88)))
                ctx.draw(unit, at: CGPoint(x: size.width / 2, y: size.height - 41), anchor: .center)
                let sub = ctx.resolve(Text("SAMPLE PEAK").font(.custom("AvenirNext-DemiBold", size: 6.5)).tracking(2)
                    .foregroundColor(ink.opacity(0.7)))
                ctx.draw(sub, at: CGPoint(x: size.width / 2, y: size.height - 26), anchor: .center)
            }
            .allowsHitTesting(false)
        }
    }
}
