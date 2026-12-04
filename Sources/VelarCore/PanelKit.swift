// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI

// MARK: - Palette (matte black PLA, coarse layer height, warm key light from the upper left)

enum Panel {
    // Print material
    static let bezel      = Color(hex: 0x0E0D0C)
    static let face       = Color(hex: 0x1C1B1A)
    static let partTop    = Color(hex: 0x2B2825)     // keys, fader knobs (lit top)
    static let partBottom = Color(hex: 0x1C1A18)
    static let partTopPressed    = Color(hex: 0x211F1C)
    static let partBottomPressed = Color(hex: 0x191715)
    static let slot       = Color(hex: 0x050404)
    static let well       = Color(hex: 0x080707)

    // Light
    static let warmLight  = Color(red: 1.0, green: 0.84, blue: 0.69)    // ~3000 K highlight
    static let warmGlow   = Color(red: 1.0, green: 0.77, blue: 0.55)

    // Print / ink
    static let ink        = Color(hex: 0xD8CCBA)                          // pad-printed labels
    static let scale      = Color(hex: 0xCDBFAC)                          // fader scale
    static let iconOff    = Color(hex: 0x7D7268)
    static let iconSoft   = Color(hex: 0xA89C8C)

    // Accents
    static let orange     = Color(hex: 0xF06A32)
    static let amber      = Color(hex: 0xFFB648)
    static let amberDim   = Color(hex: 0x4A3B2A)
    static let red        = Color(hex: 0xF04A3A)
    static let green      = Color(hex: 0x86D36B)

    // Meter
    static let meterFace  = [Color(hex: 0xF9DFAE), Color(hex: 0xE6C084), Color(hex: 0xBF9558)]
    static let meterInk   = Color(hex: 0x3C2E22)
    static let meterInkSoft = Color(hex: 0x6B5A46)
    static let meterRed   = Color(hex: 0xC33A26)
    static let meterZone  = Color(hex: 0xD4442E)

    static let layerPitch: CGFloat = 3.2                                  // "high layer height"

    static func label(_ size: CGFloat = 10.5) -> Font { .custom("AvenirNext-DemiBold", size: size) }
    static func mono(_ size: CGFloat) -> Font { .system(size: size, weight: .medium, design: .monospaced) }

    /// Rounded edge of a printed part: the top edge catches the warm light, the bottom falls off into black.
    static func chamfer(pressed: Bool = false) -> LinearGradient {
        LinearGradient(stops: [
            .init(color: warmLight.opacity(pressed ? 0.16 : 0.30), location: 0),
            .init(color: .clear, location: 0.25),
            .init(color: .clear, location: 0.75),
            .init(color: .black.opacity(pressed ? 0.6 : 0.7), location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    /// Light lip on the lower edge of a recess (light comes from above).
    static let recessLip = Color(red: 1.0, green: 0.78, blue: 0.59).opacity(0.14)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// MARK: - Surfaces

/// Coarse FDM layers: every layer has a lit upper bead and a dark seam below it.
struct PrintLayers: View {
    var highlight: Double = 0.045
    var shadow: Double = 0.42
    var pitch: CGFloat = Panel.layerPitch

    var body: some View {
        Canvas { ctx, size in
            var lit = Path(), seam = Path()
            var y: CGFloat = 0
            while y < size.height {
                lit.addRect(CGRect(x: 0, y: y, width: size.width, height: 1))
                seam.addRect(CGRect(x: 0, y: y + pitch - 1, width: size.width, height: 1))
                y += pitch
            }
            if highlight > 0 { ctx.fill(lit, with: .color(Panel.warmLight.opacity(highlight))) }
            if shadow > 0 { ctx.fill(seam, with: .color(.black.opacity(shadow))) }
        }
        .allowsHitTesting(false)
    }
}

/// Warm key light from the upper left. It reaches the whole plate (incl. the lower edge),
/// brightens the layer beads near the lamp and fades softly towards the bottom.
struct WarmLighting: View {
    var body: some View {
        ZStack {
            PrintLayers(highlight: 0.085, shadow: 0)
                .mask(EllipticalGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.4), location: 0.6),
                    .init(color: .black.opacity(0.12), location: 1),
                ], center: UnitPoint(x: 0.18, y: 0), startRadiusFraction: 0, endRadiusFraction: 1.0))
            EllipticalGradient(stops: [
                .init(color: Panel.warmGlow.opacity(0.12), location: 0),
                .init(color: Panel.warmGlow.opacity(0.05), location: 0.5),
                .init(color: .clear, location: 1),
            ], center: UnitPoint(x: 0.18, y: -0.12), startRadiusFraction: 0, endRadiusFraction: 0.95)
            EllipticalGradient(colors: [.black.opacity(0.22), .clear],
                               center: UnitPoint(x: 0.5, y: 1.25), startRadiusFraction: 0, endRadiusFraction: 0.6)
        }
        .allowsHitTesting(false)
    }
}

/// Shadow gap – horizontal
struct GrooveH: View {
    let length: CGFloat
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.black.opacity(0.85)).frame(height: 1)
            Rectangle().fill(Panel.warmLight.opacity(0.12)).frame(height: 1)
        }
        .frame(width: length)
    }
}

/// Shadow gap – vertical
struct GrooveV: View {
    let length: CGFloat
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Color.black.opacity(0.85)).frame(width: 1)
            Rectangle().fill(Panel.warmLight.opacity(0.09)).frame(width: 1)
        }
        .frame(height: length)
    }
}

struct Hexagon: Shape {
    func path(in r: CGRect) -> Path {
        let pts: [(CGFloat, CGFloat)] = [(0.25, 0.05), (0.75, 0.05), (1, 0.5), (0.75, 0.95), (0.25, 0.95), (0, 0.5)]
        var p = Path()
        for (i, q) in pts.enumerated() {
            let pt = CGPoint(x: r.minX + r.width * q.0, y: r.minY + r.height * q.1)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// Black-oxide hex socket screw
struct Screw: View {
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(hex: 0x6F6760), Color(hex: 0x2A2724), Color(hex: 0x151311)],
                                         center: UnitPoint(x: 0.32, y: 0.28), startRadius: 0, endRadius: 8))
            Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 1)
            Hexagon().fill(Color(hex: 0x0A0908)).frame(width: 6, height: 6)
        }
        .frame(width: 13, height: 13)
        .shadow(color: Panel.warmLight.opacity(0.12), radius: 0, x: 0, y: 1)
    }
}

/// Lettering milled into the faceplate: the upper inner wall lies in shadow, the lower wall
/// and the floor of the recess catch the room light (no separate light source).
/// `paintFilled`: the recess is filled with warm grey paint, like a manufacturer's logo.
struct Engraved: View {
    let text: String
    let font: Font
    var tracking: CGFloat = 0.5
    var paintFilled: Bool = false

    private var fill: LinearGradient {
        paintFilled
        ? LinearGradient(stops: [
            .init(color: Color(hex: 0x8F8679), location: 0),        // upper edge in the shadow of the recess
            .init(color: Color(hex: 0xB9AE9E), location: 0.45),
            .init(color: Color(hex: 0xCBC0AE), location: 1),
          ], startPoint: .top, endPoint: .bottom)
        : LinearGradient(stops: [
            .init(color: Color(hex: 0x090807), location: 0),
            .init(color: Color(hex: 0x161513), location: 0.45),
            .init(color: Color(hex: 0x2A2622), location: 1),
          ], startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        Text(text)
            .font(font)
            .tracking(tracking)
            .foregroundStyle(fill)
            .shadow(color: Panel.warmLight.opacity(paintFilled ? 0.35 : 0.62), radius: 0, x: 0, y: paintFilled ? 1 : 1.4)
            .shadow(color: .black.opacity(paintFilled ? 0.95 : 1), radius: 0, x: 0, y: -1)
            .fixedSize()
    }
}

/// Pad-printed label
struct PrintedLabel: View {
    let text: String
    var size: CGFloat = 10.5
    var body: some View {
        Text(text)
            .font(Panel.label(size))
            .tracking(1.6)
            .foregroundStyle(Panel.ink.opacity(0.82))
            .fixedSize()
    }
}

// MARK: - Indicators

/// 5 mm style round LED
struct LEDDot: View {
    let on: Bool
    let color: Color
    var size: CGFloat = 8

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color(hex: 0x4A3F37), Color(hex: 0x17120F)],
                                     center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.7))
                .overlay(Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 0.8))
                .shadow(color: Panel.warmLight.opacity(0.15), radius: 0, x: 0, y: 1)
            Circle()
                .fill(RadialGradient(colors: [Color.white.opacity(0.95), color, color.opacity(0.85)],
                                     center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.7))
                .shadow(color: color.opacity(0.8), radius: 3)
                .shadow(color: color.opacity(0.35), radius: 9)
                .opacity(on ? 1 : 0)
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.15), value: on)
    }
}

/// Recessed dark window with amber backlit text
struct AmberWindow<Content: View>: View {
    var cornerRadius: CGFloat = 6
    @ViewBuilder let content: () -> Content

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(LinearGradient(colors: [Color(hex: 0x070605), Color(hex: 0x100E0C)], startPoint: .top, endPoint: .bottom)
                .shadow(.inner(color: .black.opacity(0.95), radius: 2, x: 0, y: 2)))
            .shadow(color: Panel.recessLip, radius: 0, x: 0, y: 1)
            .overlay(content())
    }
}

struct AmberText: View {
    let text: String
    var size: CGFloat = 12
    var lit: Bool = true

    var body: some View {
        Text(text)
            .font(Panel.mono(size))
            .foregroundStyle(lit ? Panel.amber : Panel.amberDim)
            .shadow(color: lit ? Panel.amber.opacity(0.7) : .clear, radius: 3)
            .lineLimit(1)
    }
}

// MARK: - Keys

/// Printed key cap with coarse layers. Cast shadow falls to the lower right (lamp at the upper left).
struct KeyFace: View {
    let pressed: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 9)
            .fill(LinearGradient(colors: pressed ? [Panel.partTopPressed, Panel.partBottomPressed] : [Panel.partTop, Panel.partBottom],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(PrintLayers(highlight: 0.06, shadow: 0.4).clipShape(RoundedRectangle(cornerRadius: 9)))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Panel.chamfer(pressed: pressed), lineWidth: 1.5))
            .shadow(color: .black.opacity(pressed ? 0.8 : 0.75),
                    radius: pressed ? 0.5 : 2.5, x: pressed ? 0.5 : 2, y: pressed ? 1 : 3)
    }
}

/// Latching key in a milled pocket, LED in the key cap.
struct PanelKey<Content: View>: View {
    @Binding var isOn: Bool
    let ledColor: Color
    var help: String = ""
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 11)
                    .fill(Panel.well.shadow(.inner(color: .black.opacity(0.9), radius: 1.5, x: 0, y: 2)))
                    .shadow(color: Panel.recessLip, radius: 0, x: 0, y: 1)
                    .frame(width: 69, height: 57)
                ZStack(alignment: .top) {
                    KeyFace(pressed: isOn)
                    LEDDot(on: isOn, color: ledColor).padding(.top, 9)
                    content()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 14)
                }
                .frame(width: 64, height: 52)
                .offset(y: isOn ? 1.3 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .animation(.easeOut(duration: 0.1), value: isOn)
    }
}

// MARK: - Fader

struct FaderKnob: View {
    let active: Bool
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(LinearGradient(colors: [Color(hex: 0x2E2B28), Color(hex: 0x1D1B19)], startPoint: .top, endPoint: .bottom))
                .overlay(PrintLayers(highlight: 0.06, shadow: 0.4).clipShape(RoundedRectangle(cornerRadius: 7)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Panel.chamfer(), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.75), radius: 3.5, x: 3, y: 5)
                .shadow(color: .black.opacity(0.8), radius: 0.5, x: 0, y: 1)
            Capsule()
                .fill(active ? Panel.orange : Color(hex: 0x6E655C))
                .frame(width: 42, height: 2)
                .shadow(color: active ? Panel.orange.opacity(0.9) : .clear, radius: 2.5)
        }
        .frame(width: 54, height: 32)
        .animation(.easeOut(duration: 0.2), value: active)
    }
}

struct FaderMark {
    let pos: Double      // 0 = bottom, 1 = top
    let label: String
}

/// Vertical fader in a milled slot with printed scale.
struct PanelFader: View {
    @Binding var value: Double          // 0…1
    let active: Bool
    let marks: [FaderMark]
    let labelsRight: Bool

    static let width: CGFloat = 150
    static let travel: CGFloat = 192
    static let pad: CGFloat = 20
    static var height: CGFloat { travel + pad * 2 }

    @State private var dragStart: Double?

    var body: some View {
        let w = Self.width, h = Self.height, travel = Self.travel, pad = Self.pad
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let cx = size.width / 2
                func y(_ p: Double) -> CGFloat { pad + (1 - CGFloat(p)) * travel + 0.5 }
                let s: CGFloat = labelsRight ? 1 : -1

                var minor = Path()
                for i in 0...20 {
                    let len: CGFloat = i % 5 == 0 ? 10 : 6
                    let yy = y(Double(i) / 20)
                    minor.move(to: CGPoint(x: cx - s * 14, y: yy))
                    minor.addLine(to: CGPoint(x: cx - s * (14 + len), y: yy))
                }
                ctx.stroke(minor, with: .color(Panel.scale.opacity(0.38)), lineWidth: 1)

                var major = Path()
                for m in marks {
                    let yy = y(m.pos)
                    major.move(to: CGPoint(x: cx + s * 14, y: yy))
                    major.addLine(to: CGPoint(x: cx + s * 24, y: yy))
                    let t = ctx.resolve(Text(m.label)
                        .font(.custom("AvenirNext-Medium", size: 9.5))
                        .foregroundColor(Panel.scale.opacity(0.6)))
                    ctx.draw(t, at: CGPoint(x: cx + s * 28, y: yy), anchor: labelsRight ? .leading : .trailing)
                }
                ctx.stroke(major, with: .color(Panel.scale.opacity(0.55)), lineWidth: 1)
            }

            RoundedRectangle(cornerRadius: 4)
                .fill(Panel.slot.shadow(.inner(color: .black, radius: 1.5, x: 0, y: 2)))
                .shadow(color: Panel.recessLip, radius: 0, x: 0, y: 1)
                .frame(width: 8, height: travel + 12)
                .position(x: w / 2, y: h / 2)

            FaderKnob(active: active)
                .position(x: w / 2, y: pad + (1 - CGFloat(value)) * travel)
        }
        .frame(width: w, height: h)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if dragStart == nil { dragStart = value }
                    value = min(1, max(0, (dragStart ?? value) - Double(g.translation.height / travel)))
                }
                .onEnded { _ in dragStart = nil }
        )
    }
}

// MARK: - Small round recessed button (gear)

struct RecessedRoundButton: View {
    let systemImage: String
    var help: String = ""
    var diameter: CGFloat = 26
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: diameter * 0.5, weight: diameter < 22 ? .bold : .medium))
                .foregroundStyle(Panel.iconSoft)
                .frame(width: diameter, height: diameter)
                .background(
                    Circle()
                        .fill(LinearGradient(colors: [Color(hex: 0x0D0C0B), Color(hex: 0x1A1816)], startPoint: .top, endPoint: .bottom)
                            .shadow(.inner(color: .black.opacity(0.9), radius: 1.5, x: 0, y: 2)))
                        .shadow(color: Panel.recessLip, radius: 0, x: 0, y: 1)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Brushed aluminium slide switch

/// Fine horizontal brushing of the aluminium cap.
private struct BrushedLines: View {
    var body: some View {
        Canvas { ctx, size in
            var dark = Path(), light = Path()
            var y: CGFloat = 0
            while y < size.height {
                dark.addRect(CGRect(x: 0, y: y, width: size.width, height: 0.5))
                light.addRect(CGRect(x: 0, y: y + 0.5, width: size.width, height: 0.5))
                y += 1
            }
            ctx.fill(dark, with: .color(.black.opacity(0.075)))
            ctx.fill(light, with: .color(.white.opacity(0.08)))
        }
        .allowsHitTesting(false)
    }
}

/// Three milled grip ridges in the middle of the cap.
private struct GripRidges: View {
    var body: some View {
        Canvas { ctx, size in
            for i in 0..<3 {
                let x = CGFloat(i) * 4
                ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.black.opacity(0.42)))
                ctx.fill(Path(CGRect(x: x + 1, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.75)))
            }
        }
        .allowsHitTesting(false)
    }
}

struct AluSlideKnob: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 3.5)
            .fill(LinearGradient(stops: [
                .init(color: Color(hex: 0xF5F4F1), location: 0),
                .init(color: Color(hex: 0xD6D3CE), location: 0.4),
                .init(color: Color(hex: 0xADAAA4), location: 0.78),
                .init(color: Color(hex: 0x8E8A85), location: 1),
            ], startPoint: .top, endPoint: .bottom))
            .overlay(BrushedLines().clipShape(RoundedRectangle(cornerRadius: 3.5)))
            .overlay(GripRidges().frame(width: 10, height: 8))
            .overlay(RoundedRectangle(cornerRadius: 3.5).strokeBorder(LinearGradient(stops: [
                .init(color: .white.opacity(0.95), location: 0),
                .init(color: .clear, location: 0.3),
                .init(color: .clear, location: 0.7),
                .init(color: .black.opacity(0.35), location: 1),
            ], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 3.5).stroke(Color.black.opacity(0.6), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.75), radius: 2, x: 2, y: 3)
    }
}

/// Two-position slide switch: click to flip, or drag the cap. Off = left, on = right.
struct AluSlideSwitch: View {
    @Binding var isOn: Bool
    var help: String = ""
    @State private var dragX: CGFloat?

    private let travel: CGFloat = 13

    var body: some View {
        let restX: CGFloat = isOn ? travel : -travel
        ZStack {
            Capsule()
                .fill(Color(hex: 0x060505).shadow(.inner(color: .black, radius: 1.5, x: 0, y: 2)))
                .overlay(Capsule().strokeBorder(Color.black.opacity(0.8), lineWidth: 0.5))
                .shadow(color: Panel.warmLight.opacity(0.18), radius: 0, x: 0, y: 1)
                .frame(width: 56, height: 15)
            AluSlideKnob()
                .frame(width: 28, height: 13)
                .offset(x: dragX ?? restX)
        }
        .frame(width: 56, height: 15)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if abs(g.translation.width) > 2 {
                        dragX = min(travel, max(-travel, restX + g.translation.width))
                    }
                }
                .onEnded { g in
                    if abs(g.translation.width) <= 2 {
                        isOn.toggle()
                    } else {
                        isOn = restX + g.translation.width > 0
                    }
                    dragX = nil
                }
        )
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isOn)
        .help(help)
    }
}

// MARK: - Small brushed aluminium push button (e.g. reset)

struct AluPushButtonStyle: ButtonStyle {
    let systemImage: String

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return ZStack {
            // drilled hole
            Circle()
                .fill(Color(hex: 0x060505).shadow(.inner(color: .black, radius: 1, x: 0, y: 1.5)))
                .shadow(color: Panel.warmLight.opacity(0.18), radius: 0, x: 0, y: 1)
                .frame(width: 17, height: 17)
            // aluminium cap
            Circle()
                .fill(RadialGradient(stops: [
                    .init(color: Color(hex: 0xFBFAF8), location: 0),
                    .init(color: Color(hex: 0xD3D0CB), location: 0.45),
                    .init(color: Color(hex: 0x9B9791), location: 0.85),
                    .init(color: Color(hex: 0x7C7873), location: 1),
                ], center: UnitPoint(x: 0.38, y: 0.3), startRadius: 0, endRadius: 9))
                .overlay(Circle().strokeBorder(LinearGradient(stops: [
                    .init(color: .white.opacity(0.9), location: 0),
                    .init(color: .clear, location: 0.4),
                    .init(color: .black.opacity(0.3), location: 1),
                ], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 0.5))
                .overlay(Image(systemName: systemImage)
                    .font(.system(size: 6.5, weight: .heavy))
                    .foregroundStyle(Color(hex: 0x3B3834)))
                .frame(width: 13, height: 13)
                .brightness(pressed ? -0.06 : 0)
                .shadow(color: .black.opacity(0.75), radius: pressed ? 0.5 : 1.5,
                        x: pressed ? 0.5 : 1.5, y: pressed ? 0.8 : 2.5)
                .offset(y: pressed ? 0.8 : 0)
        }
        .frame(width: 17, height: 17)
        .contentShape(Circle())
        .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

struct AluPushButton: View {
    let systemImage: String
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(AluPushButtonStyle(systemImage: systemImage))
            .help(help)
            .accessibilityLabel(help)
    }
}

// MARK: - Raised step of the faceplate (same material, no own surface)

/// A rect with a rounded hole – used to keep a shadow outside a shape only.
private struct HoleShape: Shape {
    let cornerRadius: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addRect(rect.insetBy(dx: -24, dy: -24))
        p.addRoundedRect(in: rect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius))
        return p
    }
}

/// An area of the faceplate that stands slightly proud of the surface. It has no fill of its
/// own, so the plate's print layers and lighting continue across it. Only the edges (lit top,
/// dark bottom) and a short, soft shadow outside it give it height.
struct RaisedStep: View {
    var cornerRadius: CGFloat = 12

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color.black.opacity(0.45))
                .blur(radius: 1.5)
                .offset(x: 1, y: 2)
                .mask(HoleShape(cornerRadius: cornerRadius).fill(style: FillStyle(eoFill: true)))
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(LinearGradient(stops: [
                    .init(color: Panel.warmLight.opacity(0.24), location: 0),
                    .init(color: Panel.warmLight.opacity(0.06), location: 0.12),
                    .init(color: .clear, location: 0.5),
                    .init(color: .black.opacity(0.3), location: 0.88),
                    .init(color: .black.opacity(0.55), location: 1),
                ], startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
        }
        .allowsHitTesting(false)
    }
}
