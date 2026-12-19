import SwiftUI

/// Edits emulsion exposure + scan parameters. Every change creates a new version;
/// the original is never touched.
struct ExposureScanView: View {
    let frame: FrameRecord
    @State var params: DevelopmentParameters
    var onDevelop: (DevelopmentParameters) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var newSeed = false

    init(frame: FrameRecord, base: DevelopmentParameters, onDevelop: @escaping (DevelopmentParameters) -> Void) {
        self.frame = frame
        _params = State(initialValue: base)
        self.onDevelop = onDevelop
    }

    private var stock: FilmStock { FilmStock.stock(id: params.filmStockID) }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        stockPanel
                        exposurePanel
                        scanPanel
                        emulsionPanel
                        Button {
                            var p = params
                            if newSeed { p.seed = .random(in: 1...UInt32.max - 1) }
                            onDevelop(p)
                            dismiss()
                        } label: {
                            Text("DEVELOP NEW VERSION")
                                .font(Theme.mono(13, weight: .heavy))
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.amber))
                                .foregroundStyle(.black)
                        }
                        Text("The original stays untouched. Same seed = same crystals, so only your changes differ.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.label)
                    }
                    .padding(14)
                }
            }
            .navigationTitle("Exposure & Scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Reset") {
                        let seed = params.seed
                        params = .defaults(for: stock, seed: seed)
                    }
                }
            }
        }
    }

    private var stockPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            TechLabel("Film stock")
            Picker("Stock", selection: Binding(get: { params.filmStockID }, set: { id in
                let s = FilmStock.stock(id: id)
                let seed = params.seed
                let ev = params.exposureEV
                params = .defaults(for: s, seed: seed)
                params.exposureEV = ev
            })) {
                ForEach(FilmStock.all) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.segmented)
            Text(stock.summary).font(.system(size: 12)).foregroundStyle(Theme.label)
        }
        .panel()
    }

    private var exposurePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            TechLabel("Emulsion exposure")
            slider("Push / Pull", value: $params.exposureEV, range: -3...3, step: 1.0 / 3, format: "%+.1f EV")
        }
        .panel()
    }

    private var scanPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            TechLabel("Scan")
            if stock.type == .color {
                slider("White balance", value: $params.scan.whiteBalanceKelvin, range: 2000...7500, step: 50, format: "%.0f K")
                HStack(spacing: 8) {
                    preset("Tungsten 3200K") { params.scan.whiteBalanceKelvin = 3200 }
                    preset("Daylight 5500K") { params.scan.whiteBalanceKelvin = 5500 }
                }
            }
            slider("Scan exposure", value: $params.scan.exposureEV, range: -2...2, step: 0.1, format: "%+.1f EV")
            slider("Scan contrast", value: $params.scan.contrast, range: 0.6...2.0, step: 0.02, format: "%.2f")
            slider("Black point", value: $params.scan.blackPoint, range: 0...0.3, step: 0.005, format: "%.3f")
            slider("White point", value: $params.scan.whitePoint, range: 0.6...1.2, step: 0.005, format: "%.3f")
            if stock.type == .color {
                slider("Scan saturation", value: $params.scan.saturation, range: 0...1.6, step: 0.02, format: "%.2f")
            }
        }
        .panel()
    }

    private var emulsionPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            TechLabel("Emulsion physics")
            slider("Back-reflection (no remjet)", value: $params.halationScale, range: 0...2, step: 0.05, format: "%.2f×")
            slider("Crystal size", value: $params.grainScale, range: 0.5...2.0, step: 0.05, format: "%.2f×")
            Toggle(isOn: $newSeed) {
                Text("New crystal seed").font(.system(size: 14)).foregroundStyle(Theme.text)
            }
            Text("Halation and grain are properties of the simulated film, not overlays: back-reflection re-exposes the emulsion before development, crystal size changes the dye clouds that form.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.label)
        }
        .panel()
    }

    private func preset(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title.uppercased()).font(Theme.mono(10, weight: .bold))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(Theme.background))
                .overlay(Capsule().strokeBorder(Theme.stroke))
        }
        .foregroundStyle(Theme.text)
        .buttonStyle(.plain)
    }

    private func slider(_ title: String, value: Binding<Float>, range: ClosedRange<Float>, step: Float, format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 14)).foregroundStyle(Theme.text)
                Spacer()
                ValueText(text: String(format: format, value.wrappedValue), size: 12, color: Theme.amber)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}
