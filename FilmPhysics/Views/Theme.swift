import SwiftUI

enum Theme {
    static let background = Color(red: 0.055, green: 0.067, blue: 0.082)
    static let panel = Color(red: 0.105, green: 0.128, blue: 0.153)
    static let panelHi = Color(red: 0.145, green: 0.175, blue: 0.207)
    static let stroke = Color(red: 0.22, green: 0.26, blue: 0.30)
    static let label = Color(red: 0.55, green: 0.63, blue: 0.71)
    static let text = Color(red: 0.90, green: 0.92, blue: 0.94)
    static let amber = Color(red: 0.96, green: 0.64, blue: 0.24)
    static let red = Color(red: 0.93, green: 0.33, blue: 0.27)
    static let green = Color(red: 0.42, green: 0.80, blue: 0.52)
    static let blue = Color(red: 0.38, green: 0.66, blue: 0.98)

    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func color(_ rgb: SIMD3<Float>) -> Color {
        Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
    }

    static func thermalColor(_ level: ThermalLevel) -> Color {
        switch level {
        case .nominal: green
        case .fair: amber
        case .serious: Color.orange
        case .critical: red
        }
    }
}

struct PanelStyle: ViewModifier {
    var padding: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.panelHi, Theme.panel], startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.stroke, lineWidth: 1)
            )
    }
}

extension View {
    func panel(padding: CGFloat = 12) -> some View { modifier(PanelStyle(padding: padding)) }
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

/// Round analog temperature instrument fed by iOS thermal categories.
struct ThermalGauge: View {
    var level: ThermalLevel
    var size: CGFloat = 46

    var body: some View {
        ZStack {
            Circle().fill(Theme.panel)
            Circle().strokeBorder(Theme.stroke, lineWidth: 1)
            Circle()
                .trim(from: 0.0, to: 0.75)
                .stroke(AngularGradient(colors: [Theme.green, Theme.amber, .orange, Theme.red],
                                        center: .center, startAngle: .degrees(0), endAngle: .degrees(270)),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(135))
                .padding(6)
            Capsule()
                .fill(Theme.text)
                .frame(width: 2, height: size * 0.32)
                .offset(y: -size * 0.16)
                .rotationEffect(.degrees(-135 + 270 * level.gauge))
                .animation(.spring(duration: 0.6), value: level)
            Circle().fill(Theme.text).frame(width: 5, height: 5)
            Text("TEMP")
                .font(Theme.mono(6, weight: .bold))
                .foregroundStyle(Theme.label)
                .offset(y: size * 0.27)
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

    @State private var dragStart: Double?

    var body: some View {
        GeometryReader { geo in
            let mid = geo.size.width / 2
            Canvas { ctx, size in
                let steps = Int(((range.upperBound - range.lowerBound) / step).rounded())
                for i in 0...steps {
                    let v = range.lowerBound + Double(i) * step
                    let x = mid + CGFloat((v - value) / step) * pointsPerStep
                    guard x > -10, x < size.width + 10 else { continue }
                    let major = i % majorEvery == 0
                    let h: CGFloat = major ? 14 : 7
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: size.height - 4))
                    p.addLine(to: CGPoint(x: x, y: size.height - 4 - h))
                    ctx.stroke(p, with: .color(major ? Theme.text.opacity(0.8) : Theme.label.opacity(0.6)), lineWidth: major ? 1.5 : 1)
                }
                var needle = Path()
                needle.move(to: CGPoint(x: mid, y: 2))
                needle.addLine(to: CGPoint(x: mid, y: size.height - 2))
                ctx.stroke(needle, with: .color(Theme.amber), lineWidth: 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        if dragStart == nil { dragStart = value }
                        let raw = (dragStart ?? value) - Double(g.translation.width / pointsPerStep) * step
                        let snapped = (raw / step).rounded() * step
                        let clamped = min(range.upperBound, max(range.lowerBound, snapped))
                        if clamped != value {
                            value = clamped
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .overlay(alignment: .top) {
                Text(format(value))
                    .font(Theme.mono(11, weight: .bold))
                    .foregroundStyle(Theme.amber)
                    .offset(y: -14)
            }
        }
        .frame(height: 30)
    }
}

struct StatusBadge: View {
    var status: DevelopmentStatus
    var body: some View {
        Text(status.badge)
            .font(Theme.mono(8, weight: .bold))
            .tracking(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.85)))
            .foregroundStyle(.black)
    }

    var color: Color {
        switch status {
        case .queued, .paused: Theme.label
        case .developing: Theme.amber
        case .finished: Theme.green
        case .failed: Theme.red
        case .cancelled: Theme.stroke
        }
    }
}

func formatDuration(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded()))
    return String(format: "%d:%02d", s / 60, s % 60)
}

func formatShutter(_ seconds: Double) -> String {
    seconds >= 0.5 ? String(format: "%.1f\"", seconds) : "1/\(Int((1 / max(seconds, 1e-5)).rounded()))"
}
