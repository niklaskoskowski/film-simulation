import ImageIO
import SwiftUI

/// Renders small, fast developments of one source frame while a look is edited.
/// Uses the same physical pipeline as the queue, just at preview resolution.
@MainActor
@Observable
final class LookPreview {
    private(set) var image: UIImage?
    private(set) var busy = false
    private var task: Task<Void, Never>?
    private var lastKey: String?
    /// Decoded source; the key includes what changes the RAW decode (light adaptation, film balance).
    private var proxy: (key: String, exr: URL)?

    nonisolated static let longEdge = 900

    func request(source: URL?, parameters: DevelopmentParameters, cropZoom: Float = 1) {
        guard let source, let dev = FilmDeveloper.shared else { return }
        var p = parameters
        p.seed = 0x5EED  // fixed crystals so only the look changes
        let key = "\(source.lastPathComponent)-\(p.hashValue)-\(cropZoom)"
        guard key != lastKey else { return }
        lastKey = key
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            busy = true
            defer { busy = false }
            let src: URL
            let filmK = FilmStock.stock(id: p.filmStockID).colorTemperatureKelvin
            let adaptation = p.lightAdaptation
            let proxyKey = "\(source.path)|\(adaptation)|\(filmK)|\(cropZoom)"
            if let proxy, proxy.key == proxyKey {
                src = proxy.exr
            } else {
                let exr = FileManager.default.temporaryDirectory.appendingPathComponent("look-proxy-\(UUID().uuidString).exr")
                let ok = await Task.detached(priority: .userInitiated) {
                    (try? dev.makePreviewProxy(source: source, longEdge: Self.longEdge, lightAdaptation: adaptation,
                                               filmKelvin: filmK, cropZoom: cropZoom, to: exr)) != nil
                }.value
                if ok {
                    if let old = proxy { try? FileManager.default.removeItem(at: old.exr) }
                    proxy = (proxyKey, exr)
                }
                src = ok ? exr : source
            }
            guard !Task.isCancelled else { return }
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("look-preview-\(UUID().uuidString).jpg")
            let req = DevelopRequest(sourceURL: src, stock: FilmStock.stock(id: p.filmStockID), parameters: p,
                                     longEdge: Self.longEdge, outputJPEG: out)
            let control = DevelopControl(isFast: true, onProgress: { _, _ in }, onThermalTick: { _, _ in })
            let img: UIImage? = await Task.detached(priority: .userInitiated) {
                defer { try? FileManager.default.removeItem(at: out) }
                guard (try? await dev.develop(req, control: control)) != nil,
                      let data = try? Data(contentsOf: out) else { return nil }
                return UIImage(data: data)
            }.value
            guard !Task.isCancelled, let img else { return }
            image = img
        }
    }
}

/// Square-cornered preview with a small "developing" mark.
struct LookPreviewView: View {
    var preview: LookPreview
    var hasSource: Bool

    var body: some View {
        ZStack {
            Color.black
            if let img = preview.image {
                Image(uiImage: img).resizable().scaledToFit()
            } else {
                TechLabel(hasSource ? "Developing preview" : "Shoot or import a frame to preview looks")
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .aspectRatio(3.0 / 2.0, contentMode: .fit)
        .overlay(alignment: .topTrailing) {
            if preview.busy {
                HStack(spacing: 5) {
                    Circle().fill(Theme.accent).frame(width: 6, height: 6)
                    TechLabel("Dev", color: Theme.text)
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Color.black.opacity(0.7))
                .padding(6)
            }
        }
        .overlay(Rectangle().strokeBorder(Theme.stroke, lineWidth: 0.5))
    }
}

/// Every physical and scan setting of a look, edited on a `DevelopmentParameters` value.
/// Used by recipes and by "Exposure & Scan" on a developed frame.
struct LookEditor: View {
    @Binding var params: DevelopmentParameters
    @State private var showFilms = false

    private var stock: FilmStock { FilmStock.stock(id: params.filmStockID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Film") {
                Button { showFilms = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(stock.name.uppercased()).font(Theme.display(22)).foregroundStyle(Theme.text)
                            TechLabel("\(stock.family) · ISO \(stock.iso)")
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.label)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text(stock.summary).font(.system(size: 12)).foregroundStyle(Theme.label)
            }
            section("Exposure & process") {
                SettingSlider(title: "Exposure", value: $params.exposureEV, range: -2...2, step: 1.0 / 3, origin: 0,
                              format: { String(format: "%+.1f EV", $0) })
                SettingSlider(title: "Push / pull", value: $params.pushStops, range: -1...3, step: 0.5, origin: 0,
                              format: Self.pushText)
                if !stock.isMono && !stock.isReversal {
                    SettingSlider(title: "Bleach bypass", value: $params.silverRetention, range: 0...1, step: 0.05, origin: 0,
                                  format: { $0 == 0 ? "Off" : "\(Int(($0 * 100).rounded()))%" })
                }
            }
            section("Emulsion") {
                SettingSlider(title: "Crystal size", value: $params.grainScale, range: 0.6...1.8, step: 0.05, origin: 1,
                              format: { String(format: "%.2f×", $0) })
                SettingSlider(title: "Halation", value: $params.halationScale, range: 0...2.5, step: 0.05, origin: 1,
                              format: { String(format: "%.2f×", $0) })
            }
            section("Light") {
                SettingSlider(title: "Light filter", value: $params.lightAdaptation, range: 0...1, step: 0.05, origin: 0,
                              format: { $0 == 0 ? "None" : "\(Int(($0 * 100).rounded()))%" })
                Text("A correction filter on the lens, set from the light the camera measures. None = the film sees the real light (shade turns blue, lamps orange).")
                    .font(.system(size: 12)).foregroundStyle(Theme.label)
            }
            section(stock.isReversal ? "Projection" : "Scan") {
                if !stock.isMono {
                    SettingSlider(title: "White balance", value: $params.scan.whiteBalanceKelvin, range: 2500...9000, step: 50,
                                  origin: stock.colorTemperatureKelvin, format: { "\(Int($0)) K" })
                    SettingSlider(title: "Tint", value: $params.scan.tint, range: -1...1, step: 0.05, origin: 0,
                                  format: { $0 == 0 ? "0" : String(format: $0 > 0 ? "M %.2f" : "G %.2f", abs($0)) })
                    SettingSlider(title: "Saturation", value: $params.scan.saturation, range: 0...1.6, step: 0.02, origin: 1,
                                  format: { String(format: "%.2f", $0) })
                }
                SettingSlider(title: "Brightness", value: $params.scan.exposureEV, range: -2...2, step: 0.1, origin: 0,
                              format: { String(format: "%+.1f", $0) })
                SettingSlider(title: "Contrast", value: $params.scan.contrast, range: 0.6...1.8, step: 0.02, origin: 1,
                              format: { String(format: "%.2f", $0) })
                SettingSlider(title: "Shadows", value: $params.scan.blackPoint, range: -0.1...0.25, step: 0.005, origin: 0,
                              format: { String(format: "%+.3f", $0) })
                SettingSlider(title: "Highlights", value: $params.scan.whitePoint, range: 0.75...1.2, step: 0.005, origin: 1,
                              format: { String(format: "%.3f", $0) })
            }
        }
        .sheet(isPresented: $showFilms) {
            FilmListSheet(selectedID: params.filmStockID) { s in
                // Process and emulsion choices carry over; scan defaults belong to the stock.
                let keep = params
                params = .defaults(for: s, seed: keep.seed)
                params.exposureEV = keep.exposureEV
                params.pushStops = keep.pushStops
                params.grainScale = keep.grainScale
                params.halationScale = keep.halationScale
                params.silverRetention = s.isMono || s.isReversal ? 0 : keep.silverRetention
                params.lightAdaptation = keep.lightAdaptation
            }
            .presentationDetents([.large])
        }
    }

    static func pushText(_ v: Float) -> String {
        if v == 0 { return "Normal" }
        return v > 0 ? String(format: "Push +%g", v) : String(format: "Pull %g", v)
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TechLabel(title)
                Rule()
            }
            content()
        }
    }
}

/// Black list of films, the selected one marked in red.
struct FilmListSheet: View {
    var selectedID: String
    var onSelect: (FilmStock) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(FilmStock.all) { s in
                        Button {
                            onSelect(s)
                            dismiss()
                        } label: {
                            FilmRow(stock: s, selected: s.id == selectedID)
                        }
                        .buttonStyle(.plain)
                        Rule()
                    }
                }
                .padding(.horizontal, 16)
            }
            .background(Theme.background)
            .navigationTitle("Film")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }
}

struct FilmRow: View {
    var stock: FilmStock
    var selected: Bool
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(selected ? Theme.accent : Color.clear).frame(width: 3, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(stock.name.uppercased()).font(Theme.display(19)).foregroundStyle(Theme.text)
                TechLabel(detail ?? stock.family)
            }
            Spacer()
            Text("\(stock.iso)").font(Theme.mono(13, weight: .semibold)).foregroundStyle(selected ? Theme.text : Theme.label)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}
