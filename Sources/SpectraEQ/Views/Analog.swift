import AppKit
import SwiftUI

// Hardware-style building blocks: faceplate finishes, lettering, knobs, faders, keys and meters.

/// The metal finish of the front panel. The analyser behind the glass keeps its own `Theme`.
enum Faceplate: String, Codable, CaseIterable, Identifiable {
    case silver = "Silver"
    case champagne = "Champagne"
    case black = "Black"

    var id: String { rawValue }
    var isDark: Bool { self == .black }
    var colorScheme: ColorScheme { isDark ? .dark : .light }

    var plate: [Color] {
        switch self {
        case .silver: return [Color(white: 0.83), Color(white: 0.73)]
        case .champagne: return [Color(red: 0.84, green: 0.78, blue: 0.65), Color(red: 0.73, green: 0.66, blue: 0.52)]
        case .black: return [Color(white: 0.15), Color(white: 0.09)]
        }
    }

    /// Printed lettering.
    var ink: Color { isDark ? Color(red: 0.92, green: 0.89, blue: 0.80) : Color(white: 0.10) }
    var subdued: Color { ink.opacity(0.68) }
    var groove: Color { .black.opacity(isDark ? 0.8 : 0.28) }
    var highlight: Color { .white.opacity(isDark ? 0.10 : 0.65) }
    var lamp: Color { Color(red: 1.0, green: 0.56, blue: 0.10) }
    var warning: Color { Color(red: 0.78, green: 0.12, blue: 0.08) }
}

/// The look of the VU meter cards. Independent of the faceplate so a black panel can still
/// carry cream meters, as real hardware often does.
enum MeterFace: String, Codable, CaseIterable, Identifiable {
    case cream = "Cream"
    case studioBlack = "Studio Black"
    case sifamBlue = "Sifam Blue"
    case mint = "Mint"
    case crimson = "Crimson"
    case slate = "Slate"

    var id: String { rawValue }

    /// Dial background, lit centre first.
    var dial: (Color, Color) {
        switch self {
        case .cream: return (Color(red: 1, green: 0.93, blue: 0.70), Color(red: 0.87, green: 0.68, blue: 0.36))
        case .studioBlack: return (Color(white: 0.22), Color(white: 0.06))
        case .sifamBlue: return (Color(red: 0.62, green: 0.84, blue: 0.96), Color(red: 0.20, green: 0.42, blue: 0.66))
        case .mint: return (Color(red: 0.80, green: 0.96, blue: 0.84), Color(red: 0.31, green: 0.62, blue: 0.47))
        case .crimson: return (Color(red: 0.96, green: 0.58, blue: 0.52), Color(red: 0.48, green: 0.09, blue: 0.08))
        case .slate: return (Color(red: 0.78, green: 0.80, blue: 0.84), Color(red: 0.42, green: 0.45, blue: 0.50))
        }
    }

    /// Scale printing and lettering.
    var ink: Color {
        switch self {
        case .cream, .sifamBlue, .mint, .slate: return Color(white: 0.12)
        case .studioBlack, .crimson: return Color(white: 0.95)
        }
    }

    /// The -6 dB and above portion of the scale.
    var redZone: Color {
        switch self {
        case .cream, .sifamBlue, .mint, .slate: return Color(red: 0.72, green: 0.10, blue: 0.06)
        case .studioBlack: return Color(red: 1.0, green: 0.36, blue: 0.26)
        case .crimson: return Color(red: 1.0, green: 0.86, blue: 0.35)
        }
    }

    var needle: Color { ink }
}

private struct FaceplateKey: EnvironmentKey {
    static let defaultValue = Faceplate.silver
}

extension EnvironmentValues {
    var faceplate: Faceplate {
        get { self[FaceplateKey.self] }
        set { self[FaceplateKey.self] = newValue }
    }
}

extension Font {
    /// Geometric capitals, as printed on front panels.
    static func legend(_ size: CGFloat) -> Font { .custom("Futura-Medium", size: size) }
    /// Narrow technical numerals for scales and readouts.
    static func scale(_ size: CGFloat) -> Font { .custom("DINAlternate-Bold", size: size) }
}

struct Legend: View {
    @Environment(\.faceplate) private var face
    var text: String
    var size: CGFloat = 9

    var body: some View {
        Text(text.uppercased())
            .font(.legend(size))
            .tracking(1.4)
            .foregroundStyle(face.ink)
            .lineLimit(1)
            .fixedSize()
    }
}

/// Brushed metal. The grain is generated from a fixed sequence so it never shimmers between redraws.
struct BrushedPlate: View {
    @Environment(\.faceplate) private var face

    var body: some View {
        ZStack {
            LinearGradient(colors: face.plate, startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                var seed: UInt64 = 0x5EED
                func next() -> Double {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return Double(seed >> 33) / Double(1 << 31)
                }
                for y in stride(from: 0.0, to: size.height, by: 1.5) {
                    let line = Path(CGRect(x: next() * -80, y: y, width: size.width + 80, height: 0.7))
                    let light = next() > 0.5
                    context.fill(line, with: .color((light ? Color.white : .black).opacity(next() * 0.07)))
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// A line milled into the plate.
struct Groove: View {
    @Environment(\.faceplate) private var face

    var body: some View {
        VStack(spacing: 0) {
            face.groove.frame(height: 1)
            face.highlight.frame(height: 1)
        }
    }
}

/// A section of the front panel, titled between two engraved rules.
struct Panel<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Groove().frame(width: 14)
                Legend(text: title, size: 10)
                Groove()
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Sinks the view into the plate, as a display window or slot.
    func recessed(_ fill: Color, radius: CGFloat = 3) -> some View {
        background(RoundedRectangle(cornerRadius: radius).fill(fill.shadow(.inner(color: .black.opacity(0.55), radius: 2, y: 1))))
    }
}

/// A square mechanical push key. With `lit` set it carries an indicator lamp.
struct KeyStyle: ButtonStyle {
    var lit: Bool?

    func makeBody(configuration: Configuration) -> some View {
        KeyCap(label: configuration.label, lit: lit, pressed: configuration.isPressed)
    }

    private struct KeyCap<Label: View>: View {
        @Environment(\.faceplate) private var face
        @Environment(\.isEnabled) private var isEnabled
        let label: Label
        let lit: Bool?
        let pressed: Bool

        var body: some View {
            let down = pressed || lit == true
            HStack(spacing: 6) {
                if let lit { Lamp(isOn: lit) }
                label
                    .font(.legend(9))
                    .textCase(.uppercase)
                    .foregroundStyle(face.ink)
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: 2)
                    .fill(LinearGradient(
                        colors: down ? face.plate.reversed() : [face.plate[0], face.plate[1]],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .shadow(color: .black.opacity(down ? 0.15 : 0.45), radius: down ? 0.5 : 1.5, y: down ? 0.5 : 2)
            )
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(face.groove, lineWidth: 1))
            .offset(y: down ? 1 : 0)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
        }
    }
}

/// An on/off key with a lamp.
struct LampKey: View {
    var title: String
    @Binding var isOn: Bool

    var body: some View {
        Button(title) { isOn.toggle() }
            .buttonStyle(KeyStyle(lit: isOn))
            .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct Lamp: View {
    @Environment(\.faceplate) private var face
    var isOn: Bool
    var color: Color?

    var body: some View {
        let glow = color ?? face.lamp
        Circle()
            .fill(isOn ? glow : Color(white: 0.28))
            .overlay(Circle().strokeBorder(.black.opacity(0.5), lineWidth: 0.5))
            .frame(width: 7, height: 7)
            .shadow(color: isOn ? glow.opacity(0.9) : .clear, radius: 4)
    }
}

/// A rotary control. Drag up or down to turn (hold Shift for fine steps); double-click to reset.
struct Knob: View {
    @Environment(\.faceplate) private var face

    var title: String
    var value: Double
    var range: ClosedRange<Double>
    var logarithmic = false
    var resetValue: Double?
    var diameter: CGFloat = 54
    var onChange: (Double) -> Void

    /// Unrounded travel while dragging, so that stepped values still move under small drags.
    @ViewState private var travel: Double?
    @ViewState private var lastY: CGFloat = 0

    private static let sweep = 270.0

    private func position(of value: Double) -> Double {
        let t = logarithmic
            ? log(value / range.lowerBound) / log(range.upperBound / range.lowerBound)
            : (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return min(max(t, 0), 1)
    }

    private func value(at position: Double) -> Double {
        let t = min(max(position, 0), 1)
        return logarithmic
            ? range.lowerBound * pow(range.upperBound / range.lowerBound, t)
            : range.lowerBound + t * (range.upperBound - range.lowerBound)
    }

    private func nudge(_ amount: Double) {
        onChange(value(at: position(of: value) + amount))
    }

    var body: some View {
        let angle = Angle.degrees(position(of: value) * Self.sweep - Self.sweep / 2)
        ZStack {
            ForEach(0..<11, id: \.self) { tick in
                Rectangle()
                    .fill(face.ink.opacity(0.7))
                    .frame(width: 1, height: tick % 5 == 0 ? 6 : 3)
                    .offset(y: -diameter / 2 - 6)
                    .rotationEffect(.degrees(Double(tick) * Self.sweep / 10 - Self.sweep / 2))
            }
            // Skirt and lighting stay put; only the pointer turns.
            Circle()
                .fill(AngularGradient(
                    colors: [0.75, 0.42, 0.88, 0.38, 0.75].map { Color(white: face.isDark ? $0 * 0.45 : $0) },
                    center: .center
                ))
                .shadow(color: .black.opacity(0.55), radius: 3, y: 3)
            Circle()
                .fill(LinearGradient(
                    colors: [Color(white: face.isDark ? 0.30 : 0.93), Color(white: face.isDark ? 0.12 : 0.66)],
                    startPoint: .top, endPoint: .bottom
                ))
                .padding(diameter * 0.13)
            Capsule()
                .fill(face.ink)
                .frame(width: 2.5, height: diameter * 0.27)
                .offset(y: -diameter * 0.24)
                .rotationEffect(angle)
        }
        .frame(width: diameter, height: diameter)
        .padding(9)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    let start = travel ?? position(of: value)
                    let delta = drag.translation.height - (travel == nil ? 0 : lastY)
                    let span: CGFloat = NSEvent.modifierFlags.contains(.shift) ? 700 : 160
                    let next = min(max(start - Double(delta / span), 0), 1)
                    travel = next
                    lastY = drag.translation.height
                    onChange(value(at: next))
                }
                .onEnded { _ in travel = nil }
        )
        .onTapGesture(count: 2) { if let resetValue { onChange(resetValue) } }
        .focusable(interactions: .activate)
        .onMoveCommand { direction in
            switch direction {
            case .up, .right: nudge(0.02)
            case .down, .left: nudge(-0.02)
            @unknown default: break
            }
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: onChange), in: range) { Text(title) }
        }
    }
}

/// A vertical slide fader with a detent at zero. It moves only when dragged, so a click cannot
/// jump the gain.
struct Fader: View {
    @Environment(\.faceplate) private var face

    var title: String
    var value: Double
    var range: ClosedRange<Double>
    var onChange: (Double) -> Void

    /// The value when the current drag began.
    @ViewState private var dragStart: Double?

    private static let height: CGFloat = 118
    private static let cap: CGFloat = 14

    private func offset(for value: Double) -> CGFloat {
        let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return (0.5 - CGFloat(t)) * (Self.height - Self.cap)
    }

    var body: some View {
        ZStack {
            ForEach(0..<9, id: \.self) { tick in
                let level = range.lowerBound + Double(tick) / 8 * (range.upperBound - range.lowerBound)
                HStack(spacing: 14) {
                    Rectangle().frame(width: tick == 4 ? 9 : 5, height: 1)
                    Rectangle().frame(width: tick == 4 ? 9 : 5, height: 1)
                }
                .foregroundStyle(face.ink.opacity(tick == 4 ? 0.9 : 0.45))
                .offset(y: offset(for: level))
            }
            Color.clear
                .frame(width: 5, height: Self.height)
                .recessed(Color(white: 0.06), radius: 2.5)
            RoundedRectangle(cornerRadius: 2)
                .fill(LinearGradient(
                    colors: [Color(white: 0.34), Color(white: 0.08), Color(white: 0.24)],
                    startPoint: .top, endPoint: .bottom
                ))
                .overlay(Rectangle().fill(Color(white: 0.92)).frame(height: 1.5))
                .frame(width: 24, height: Self.cap)
                .shadow(color: .black.opacity(0.55), radius: 2, y: 2)
                .offset(y: offset(for: value))
        }
        .frame(width: 40, height: Self.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    let start = dragStart ?? value
                    dragStart = start
                    let perPoint = (range.upperBound - range.lowerBound) / Double(Self.height - Self.cap)
                    let raw = min(max(start - Double(drag.translation.height) * perPoint, range.lowerBound), range.upperBound)
                    onChange(abs(raw) < 0.7 ? 0 : raw)
                }
                .onEnded { _ in dragStart = nil }
        )
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: onChange), in: range) { Text(title) }
        }
    }
}

/// A moving-needle peak meter on a lamp-lit card.
struct NeedleMeter: View {
    var title: String
    /// Linear peak, where 1 is full scale.
    var peak: Float
    var meterFace: MeterFace = .cream

    private static let floorDB = -48.0

    private var level: Double {
        let db = peak > 0 ? 20 * log10(Double(peak)) : Self.floorDB
        return min(max(1 - db / Self.floorDB, 0), 1)
    }

    var body: some View {
        ZStack {
            MeterCard(title: title, meterFace: meterFace)
            Needle(level: level)
                .stroke(meterFace.needle, lineWidth: 1.3)
                .animation(.easeOut(duration: 0.12), value: level)
        }
        .frame(width: 168, height: 92)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color(white: 0.1), lineWidth: 3))
        .shadow(color: .white.opacity(0.35), radius: 0, y: 1)
        .accessibilityElement()
        .accessibilityLabel("\(title) level")
        .accessibilityValue(peak > 0 ? String(format: "%.0f dBFS", 20 * log10(Double(peak))) : "silent")
    }
}

private enum MeterGeometry {
    static func point(level: Double, radius: CGFloat, in size: CGSize) -> CGPoint {
        let angle = (level - 0.5) * 92 * .pi / 180
        return CGPoint(
            x: size.width / 2 + radius * CGFloat(sin(angle)),
            y: size.height + 8 - radius * CGFloat(cos(angle))
        )
    }
}

private struct Needle: Shape {
    var level: Double
    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: MeterGeometry.point(level: level, radius: 10, in: rect.size))
        path.addLine(to: MeterGeometry.point(level: level, radius: rect.height - 12, in: rect.size))
        return path
    }
}

private struct MeterCard: View {
    var title: String
    var meterFace: MeterFace

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                Gradient(colors: [meterFace.dial.0, meterFace.dial.1]),
                center: CGPoint(x: size.width / 2, y: size.height * 0.7),
                startRadius: 0, endRadius: size.width * 0.65
            ))
            let radius = size.height - 20
            let ink = meterFace.ink
            let red = meterFace.redZone
            for db in stride(from: -48, through: 0, by: 6) {
                let level = 1 + Double(db) / 48
                var tick = Path()
                tick.move(to: MeterGeometry.point(level: level, radius: radius, in: size))
                tick.addLine(to: MeterGeometry.point(level: level, radius: radius + 6, in: size))
                let color = db >= -6 ? red : ink
                context.stroke(tick, with: .color(color), lineWidth: db >= -6 ? 2 : 1)
                if db % 12 == 0 {
                    context.draw(
                        Text(db == 0 ? "0" : "−\(-db)").font(.scale(8)).foregroundStyle(color),
                        at: MeterGeometry.point(level: level, radius: radius + 12, in: size)
                    )
                }
            }
            context.draw(
                Text("\(title.uppercased())  dB").font(.legend(8)).foregroundStyle(ink),
                at: CGPoint(x: size.width / 2, y: size.height - 24)
            )
        }
    }
}
