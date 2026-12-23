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
    private var proxy: (key: String, file: URL)?

    /// Preview resolution: bigger on iPad, where the photo fills most of the screen.
    let longEdge: Int = UIDevice.current.userInterfaceIdiom == .pad ? 1800 : 900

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
                src = proxy.file
            } else {
                let exr = FileManager.default.temporaryDirectory.appendingPathComponent("look-proxy-\(UUID().uuidString).tiff")
                let edge = longEdge
            let ok = await Task.detached(priority: .userInitiated) {
                    (try? dev.makePreviewProxy(source: source, longEdge: edge, lightAdaptation: adaptation,
                                               filmKelvin: filmK, cropZoom: cropZoom, to: exr)) != nil
                }.value
                if ok {
                    if let old = proxy { try? FileManager.default.removeItem(at: old.file) }
                    proxy = (proxyKey, exr)
                }
                src = ok ? exr : source
            }
            let edge = longEdge
            guard !Task.isCancelled else { return }
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("look-preview-\(UUID().uuidString).jpg")
            let req = DevelopRequest(sourceURL: src, stock: FilmStock.stock(id: p.filmStockID), parameters: p,
                                     longEdge: edge, outputJPEG: out)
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
    /// Fill the space it is given (iPad side-by-side) instead of a fixed 3:2 strip.
    var fill = false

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
        .aspectRatio(fill ? nil : 3.0 / 2.0, contentMode: .fit)
        .frame(maxWidth: fill ? .infinity : nil, maxHeight: fill ? .infinity : nil)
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

/// Photo and controls of a look editor. Wide screens (iPad) put the photo on the left
/// and the controls in a scrolling column on the right, like a desktop raw editor;
/// compact screens stack them.
struct EditorLayout<Controls: View>: View {
    var preview: LookPreview
    var hasSource: Bool
    @ViewBuilder var controls: () -> Controls
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular {
            HStack(spacing: 0) {
                LookPreviewView(preview: preview, hasSource: hasSource, fill: true)
                    .padding(16)
                Rectangle().fill(Theme.stroke).frame(width: 0.5)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { controls() }
                        .padding(16)
                }
                .frame(width: 380)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LookPreviewView(preview: preview, hasSource: hasSource)
                    controls()
                }
                .padding(16)
            }
        }
    }
}

extension View {
    /// Full screen on iPad (room for photo and controls side by side), a sheet on iPhone.
    @ViewBuilder
    func editorPresentation<Item: Identifiable, C: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> C) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            fullScreenCover(item: item, content: content)
        } else {
            sheet(item: item, content: content)
        }
    }

    @ViewBuilder
    func editorPresentation<C: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> C) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            fullScreenCover(isPresented: isPresented, content: content)
        } else {
            sheet(isPresented: isPresented, content: content)
        }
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
                SettingSlider(title: "Film speed", value: filmSpeedStops, range: -1...5, step: 1.0 / 3,
                              origin: log2(Float(stock.iso) / 100),
                              format: { v in
                                  let iso = Int(Self.nominalISO(100 * pow(2, v)))
                                  return iso == stock.iso ? "ISO \(iso) · native" : "ISO \(iso)"
                              })
                SettingSlider(title: "Grain amount", value: $params.grainAmount, range: 0...2.5, step: 0.05, origin: 1,
                              format: { $0 == 0 ? "Off" : String(format: "%.2f×", $0) })
                SettingSlider(title: "Crystal size", value: $params.grainScale, range: 0.6...1.8, step: 0.05, origin: 1,
                              format: { String(format: "%.2f×", $0) })
                SettingSlider(title: "Cloud softness", value: $params.cloudSoftness, range: 0.6...1.8, step: 0.05, origin: 1,
                              format: { String(format: "%.2f×", $0) })
                SettingSlider(title: "Size spread", value: $params.sizeSpread, range: 0.4...1.8, step: 0.05, origin: 1,
                              format: { String(format: "%.2f×", $0) })
                Text("Speed: a faster emulsion of the same film, coarser grain. Amount: how visible the grain is. Size: bigger crystals, coarser grain. Softness: smeared vs. crisp dye clouds. Spread: even vs. clumpy.")
                    .font(.system(size: 12)).foregroundStyle(Theme.label)
                SettingSlider(title: "Edge effect", value: $params.edgeEffect, range: 0...2, step: 0.05, origin: 1,
                              format: { $0 == 0 ? "Off" : String(format: "%.2f×", $0) })
                Text("Developed areas slow down their surroundings: crisper edges and cleaner colour, as in real film.")
                    .font(.system(size: 12)).foregroundStyle(Theme.label)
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
                params.grainAmount = keep.grainAmount
                params.cloudSoftness = keep.cloudSoftness
                params.sizeSpread = keep.sizeSpread
                params.filmISO = keep.filmISO
                params.edgeEffect = keep.edgeEffect
                params.halationScale = keep.halationScale
                params.silverRetention = s.isMono || s.isReversal ? 0 : keep.silverRetention
                params.lightAdaptation = keep.lightAdaptation
            }
            .presentationDetents([.large])
        }
    }

    /// Film speed as stops above ISO 100 (50 … 3200); the stock's own speed clears the override.
    private var filmSpeedStops: Binding<Float> {
        Binding(get: { log2((params.filmISO ?? Float(stock.iso)) / 100) },
                set: { v in
                    let iso = Self.nominalISO(100 * pow(2, v))
                    params.filmISO = abs(iso - Float(stock.iso)) < 0.5 ? nil : iso
                })
    }

    /// Nearest value of the standard third-stop ISO series.
    nonisolated static func nominalISO(_ v: Float) -> Float {
        let series: [Float] = [50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800,
                               1000, 1250, 1600, 2000, 2500, 3200]
        return series.min { abs(log2($0 / v)) < abs(log2($1 / v)) } ?? v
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
