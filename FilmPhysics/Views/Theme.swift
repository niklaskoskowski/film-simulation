import SwiftUI

/// Design system: black, white in a few steps, one red. No gradients, no other hues.
/// Hairline rules and small radii, like the engraved top plate of a film camera.
enum Theme {
    static let background = Color.black
    static let panel = Color(white: 0.065)
    static let panelHi = Color(white: 0.11)
    static let stroke = Color(white: 1, opacity: 0.14)
    static let rule = Color(white: 1, opacity: 0.08)
    static let label = Color(white: 1, opacity: 0.52)
    static let text = Color(white: 0.96)
    /// The only colour in the interface.
    static let accent = Color(red: 0.90, green: 0.16, blue: 0.13)

    // Older names map onto the monochrome palette.
    static let amber = accent
    static let red = accent
    static let green = text
    static let blue = text

    static let radius: CGFloat = 6

    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// Engraved-style display face for names and big values.
    static func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .default).width(.condensed)
    }

    static func color(_ rgb: SIMD3<Float>) -> Color {
        Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
    }

    static func thermalColor(_ level: ThermalLevel) -> Color {
        switch level {
        case .nominal, .fair: text
        case .serious, .critical: accent
        }
    }
}

struct PanelStyle: ViewModifier {
    var padding: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 0.5))
    }
}

extension View {
    func panel(padding: CGFloat = 12) -> some View { modifier(PanelStyle(padding: padding)) }
}

/// Text tabs with a red underline for the selected one (replaces segmented controls).
struct UnderlineTabs<T: Hashable>: View {
    var items: [(T, String)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0) { item in
                Button { selection = item.0 } label: {
                    VStack(spacing: 6) {
                        TechLabel(item.1, color: selection == item.0 ? Theme.text : Theme.label)
                        Rectangle().fill(selection == item.0 ? Theme.accent : Theme.rule).frame(height: selection == item.0 ? 2 : 0.5)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Thin full-width rule between groups.
struct Rule: View {
    var body: some View { Rectangle().fill(Theme.rule).frame(height: 0.5) }
}

/// Outlined, square-ish button in the camera style. `prominent` fills it white.
struct CameraButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.mono(11, weight: .bold))
            .tracking(1.2)
            .textCase(.uppercase)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .foregroundStyle(prominent ? Color.black : (destructive ? Theme.accent : Theme.text))
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(prominent ? Theme.text : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius)
                .strokeBorder(prominent ? Color.clear : (destructive ? Theme.accent.opacity(0.6) : Theme.stroke), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Minimal slider: hairline track, white fill from the default, red index mark.
struct LineSlider: View {
    @Binding var value: Float
    var range: ClosedRange<Float>
    var step: Float
    /// Value the fill starts from (e.g. 0 for EV, 1 for factors).
    var origin: Float? = nil

    @State private var dragStart: Float?

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let span = range.upperBound - range.lowerBound
            let x = { (v: Float) in CGFloat((v - range.lowerBound) / span) * w }
            let o = origin ?? range.lowerBound
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.stroke).frame(height: 1)
                Rectangle().fill(Theme.text)
                    .frame(width: abs(x(value) - x(o)), height: 2)
                    .offset(x: min(x(value), x(o)))
                if origin != nil {
                    Rectangle().fill(Theme.label).frame(width: 1, height: 8).offset(x: x(o))
                }
                Rectangle().fill(Theme.accent).frame(width: 3, height: 18).offset(x: x(value) - 1.5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                if dragStart == nil { dragStart = value }
                let raw = range.lowerBound + Float(d.location.x / max(w, 1)) * span
                let snapped = (raw / step).rounded() * step
                let v = min(range.upperBound, max(range.lowerBound, snapped))
                if v != value {
                    value = v
                    UISelectionFeedbackGenerator().selectionChanged()
                }
            }.onEnded { _ in dragStart = nil })
        }
        .frame(height: 28)
    }
}

/// Label · value row with a line slider underneath, like a camera menu entry.
struct SettingSlider: View {
    var title: String
    @Binding var value: Float
    var range: ClosedRange<Float>
    var step: Float
    var origin: Float? = nil
    var format: (Float) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                TechLabel(title, color: Theme.text)
                Spacer()
                Text(format(value)).font(Theme.mono(13, weight: .semibold)).foregroundStyle(Theme.text)
                    .monospacedDigit()
            }
            LineSlider(value: $value, range: range, step: step, origin: origin)
        }
        .padding(.vertical, 4)
    }
}

struct TechLabel: View {
    var text: String
    var color: Color = Theme.label
    init(_ text: String, color: Color = Theme.label) {
        self.text = text
        self.color = color
    }
    var body: some View {
        Text(text.uppercased())
            .font(Theme.mono(10, weight: .semibold))
            .tracking(1.4)
            .foregroundStyle(color)
    }
}

struct ValueText: View {
    var text: String
    var size: CGFloat = 15
    var color: Color = Theme.text
    var body: some View {
        Text(text).font(Theme.mono(size, weight: .semibold)).foregroundStyle(color)
    }
}

/// Temperature as a row of segments (like a battery gauge); the last ones turn red.
struct ThermalGauge: View {
    var level: ThermalLevel
    var size: CGFloat = 46

    var body: some View {
        let lit = Int((level.gauge * 4).rounded(.up))
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { i in
                Rectangle()
                    .fill(i < max(1, lit) ? (i >= 2 ? Theme.accent : Theme.text) : Theme.stroke)
                    .frame(width: size * 0.09, height: size * 0.26)
            }
        }
        .padding(.horizontal, size * 0.08)
        .frame(height: size * 0.5)
        .overlay(alignment: .bottom) {
            Text("TEMP").font(Theme.mono(max(6, size * 0.14), weight: .bold)).foregroundStyle(Theme.label)
                .offset(y: size * 0.2)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Thermal state \(level.label)")
    }
}

/// Horizontal tick ruler used as EV / ISO / shutter dial.
struct TickDial: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var pointsPerStep: CGFloat = 14
    var majorEvery: Int = 3
    var format: (Double) -> String
    /// Engraved numbers under the major ticks (nil = none).
    var tickLabel: ((Double) -> String)? = nil
    var showsValue = true

    /// Upright scale for the iPad's side bar: larger values at the top, fills its height.
    var vertical = false

    @State private var dragStart: Double?

    var body: some View {
        if vertical { verticalBody } else { horizontalBody }
    }

    private func move(by steps: Double) {
        if dragStart == nil { dragStart = value }
        let snapped = (((dragStart ?? value) + steps * step) / step).rounded() * step
        let clamped = min(range.upperBound, max(range.lowerBound, snapped))
        if clamped != value {
            value = clamped
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }

    private var verticalBody: some View {
        Canvas { ctx, size in
            let mid = size.height / 2
            let steps = Int(((range.upperBound - range.lowerBound) / step).rounded())
            for i in 0...steps {
                let v = range.lowerBound + Double(i) * step
                let y = mid - CGFloat((v - value) / step) * pointsPerStep
                guard y > 0, y < size.height else { continue }
                let major = i % majorEvery == 0
                var p = Path()
                p.move(to: CGPoint(x: 4, y: y))
                p.addLine(to: CGPoint(x: major ? 18 : 11, y: y))
                ctx.stroke(p, with: .color(major ? Theme.text : Theme.label.opacity(0.7)), lineWidth: major ? 1 : 0.6)
                if major, let tickLabel {
                    let near = abs(v - value) < step / 2
                    ctx.draw(Text(tickLabel(v)).font(Theme.mono(11, weight: .semibold))
                                .foregroundStyle(near ? Theme.text : Theme.label),
                             at: CGPoint(x: 32, y: y), anchor: .leading)
                }
            }
            var needle = Path()
            needle.move(to: CGPoint(x: 0, y: mid))
            needle.addLine(to: CGPoint(x: 26, y: mid))
            ctx.stroke(needle, with: .color(Theme.amber), lineWidth: 2)
            if showsValue {
                ctx.draw(Text(format(value)).font(Theme.mono(11, weight: .bold)).foregroundStyle(Theme.text),
                         at: CGPoint(x: 32, y: mid), anchor: .leading)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { g in move(by: Double(g.translation.height / pointsPerStep)) }
                .onEnded { _ in dragStart = nil }
        )
        .frame(maxHeight: .infinity)
    }

    private var horizontalBody: some View {
        GeometryReader { geo in
            let mid = geo.size.width / 2
            Canvas { ctx, size in
                let steps = Int(((range.upperBound - range.lowerBound) / step).rounded())
                for i in 0...steps {
                    let v = range.lowerBound + Double(i) * step
                    let x = mid + CGFloat((v - value) / step) * pointsPerStep
                    guard x > -10, x < size.width + 10 else { continue }
                    let major = i % majorEvery == 0
                    let h: CGFloat = major ? 12 : 6
                    let base: CGFloat = tickLabel == nil ? size.height - 4 : size.height - 18
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: base))
                    p.addLine(to: CGPoint(x: x, y: base - h))
                    if major, let tickLabel {
                        let near = abs(v - value) < step / 2
                        ctx.draw(Text(tickLabel(v)).font(Theme.mono(10, weight: .semibold))
                                    .foregroundStyle(near ? Theme.text : Theme.label),
                                 at: CGPoint(x: x, y: size.height - 7))
                    }
                    ctx.stroke(p, with: .color(major ? Theme.text : Theme.label.opacity(0.7)), lineWidth: major ? 1 : 0.6)
                }
                var needle = Path()
                needle.move(to: CGPoint(x: mid, y: 0))
                needle.addLine(to: CGPoint(x: mid, y: tickLabel == nil ? size.height - 2 : size.height - 16))
                ctx.stroke(needle, with: .color(Theme.amber), lineWidth: 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { g in move(by: -Double(g.translation.width / pointsPerStep)) }
                    .onEnded { _ in dragStart = nil }
            )
            .overlay(alignment: .top) {
                if showsValue {
                    Text(format(value))
                        .font(Theme.mono(11, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .offset(y: -14)
                }
            }
        }
        .frame(height: tickLabel == nil ? 30 : 42)
    }
}

struct StatusBadge: View {
    var status: DevelopmentStatus
    var body: some View {
        Text(status.badge)
            .font(Theme.mono(8, weight: .bold))
            .tracking(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .foregroundStyle(filled ? Color.black : color)
            .background(RoundedRectangle(cornerRadius: 2).fill(filled ? color : Color.black.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(filled ? Color.clear : color.opacity(0.7), lineWidth: 0.5))
    }

    private var filled: Bool { status == .developing || status == .finished }

    var color: Color {
        switch status {
        case .developing, .failed: Theme.accent
        case .finished: Theme.text
        case .queued, .paused, .cancelled: Theme.label
        }
    }
}

func formatDuration(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "—:——" }
    let s = max(0, Int(min(seconds, 359_999).rounded()))
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// AVFoundation reports an invalid CMTime (NaN) while the session stops, e.g. when
/// leaving the camera tab; `Int(NaN)` traps, so every value is checked first.
func formatShutter(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "—" }
    return seconds >= 0.5 ? String(format: "%.1f\"", seconds) : "1/\(Int((1 / max(seconds, 1e-5)).rounded()))"
}

func formatISO(_ iso: Float) -> String {
    guard iso.isFinite, iso > 0 else { return "—" }
    return "\(Int(iso.rounded()))"
}
