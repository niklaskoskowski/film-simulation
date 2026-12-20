import SwiftUI
import simd

/// Renders the simulated emulsion: dye clouds are regenerated from the crystal seed and
/// tested against the stored exposure map — zooming re-renders structure, it never
/// just scales pixels.
struct GrainMicroscopeView: View {
    let frame: FrameRecord
    let version: DevelopmentVersion
    let image: UIImage?

    @Environment(FrameStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var grainMap: GrainMap?
    @State private var loadFailed = false
    @State private var mode: Mode = .grain
    @State private var projection: Projection = .top
    @State private var layers: Set<Int> = [0, 1, 2]
    @State private var showNegative = false
    @State private var showUnexposed = false
    @State private var zoom: Double = 1
    @State private var center: SIMD2<Float>?
    @State private var panStart: SIMD2<Float>?
    @State private var zoomStart: Double?
    @State private var yaw: Double = 0.6
    @State private var pitch: Double = 0.9
    @State private var rotateStart: (Double, Double)?

    enum Mode: String, CaseIterable, Identifiable { case photo = "Photo", grain = "Grain"; var id: String { rawValue } }
    enum Projection: String, CaseIterable, Identifiable {
        case threeD = "3D", top = "Top", side = "Side", orbit = "Orbit"
        var id: String { rawValue }
    }

    static let maxZoom: Double = 1200
    static let maxCrystals = 42_000

    private var stock: FilmStock { version.stock }
    private var models: [LayerModel] {
        stock.layerModels(version.parameters)
    }

    private var filmSize: SIMD2<Float> {
        if let g = grainMap { return g.filmSize }
        let longEdge = FilmFormat.longEdgeMicrometers
        if let img = image, img.size.width > 0 {
            let aspect = Float(img.size.height / img.size.width)
            return img.size.width >= img.size.height ? SIMD2(longEdge, longEdge * aspect) : SIMD2(longEdge / aspect, longEdge)
        }
        return SIMD2(longEdge, FilmFormat.shortEdgeMicrometers)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                canvasLayer(size: geo.size)
                    .gesture(panGesture(size: geo.size).simultaneously(with: zoomGesture))
            }
            .ignoresSafeArea()
            overlays
        }
        .statusBarHidden()
        .task {
            if let url = store.grainDataURL(version) {
                let map = await Task.detached { GrainMap(url: url) }.value
                grainMap = map
                loadFailed = map == nil
            } else {
                loadFailed = true
            }
            if center == nil { center = filmSize / 2 }
            if let d = DebugHooks.microscope {
                projection = Projection.allCases.first { $0.rawValue.lowercased() == d.projection.lowercased() } ?? .top
                zoom = d.zoom
                if let c = d.center { center = c * filmSize }
                DebugHooks.microscope = nil
            }
        }
    }

    // MARK: Canvas

    @ViewBuilder
    private func canvasLayer(size: CGSize) -> some View {
        if projection == .orbit && mode == .grain {
            TimelineView(.animation) { tl in
                let t = tl.date.timeIntervalSinceReferenceDate
                canvas(size: size, yawOverride: t * 0.35)
            }
        } else {
            canvas(size: size, yawOverride: nil)
        }
    }

    private func canvas(size: CGSize, yawOverride: Double?) -> some View {
        let sprites = SpriteSet.shared
        return Canvas(rendersAsynchronously: false) { ctx, sz in
            let c = center ?? filmSize / 2
            let umPerPt = filmSize.x / Float(sz.width) / Float(zoom)
            let showGrain = mode == .grain && grainMap != nil
            let count = estimatedCrystals(size: sz, umPerPt: umPerPt)
            if !showGrain || (projection != .threeD && projection != .orbit && count > Self.maxCrystals) {
                drawPhoto(ctx: &ctx, size: sz, center: c, umPerPt: umPerPt, dim: showGrain)
                return
            }
            guard let map = grainMap else { return }
            switch projection {
            case .top:
                drawTop(ctx: &ctx, size: sz, center: c, umPerPt: umPerPt, map: map, sprites: sprites)
            case .side:
                drawSide(ctx: &ctx, size: sz, center: c, umPerPt: umPerPt, map: map, sprites: sprites)
            case .threeD, .orbit:
                drawVolume(ctx: &ctx, size: sz, center: c, umPerPt: umPerPt, map: map, sprites: sprites,
                           yaw: yawOverride ?? yaw, pitch: yawOverride == nil ? pitch : 0.95)
            }
        }
        .drawingGroup()
    }

    private func estimatedCrystals(size: CGSize, umPerPt: Float) -> Int {
        let area = Float(size.width * size.height) * umPerPt * umPerPt
        return models.filter { layers.contains($0.channel) }.reduce(0) { acc, m in
            acc + Int(area / (m.cell * m.cell) * Float(m.count))
        }
    }

    private func drawPhoto(ctx: inout GraphicsContext, size: CGSize, center: SIMD2<Float>, umPerPt: Float, dim: Bool) {
        guard let image else { return }
        let w = CGFloat(filmSize.x / umPerPt), h = CGFloat(filmSize.y / umPerPt)
        let origin = CGPoint(x: size.width / 2 - CGFloat(center.x / umPerPt), y: size.height / 2 - CGFloat(center.y / umPerPt))
        var c2 = ctx
        if showNegative { c2.addFilter(.colorInvert()) }
        c2.draw(Image(uiImage: image).interpolation(zoom > 8 ? .none : .high),
                in: CGRect(origin: origin, size: CGSize(width: w, height: h)))
        if dim { ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.35))) }
    }

    /// Crystals of the enabled layers inside a µm rectangle.
    private func crystals(in rect: (min: SIMD2<Float>, max: SIMD2<Float>), map: GrainMap) -> [(Crystal, Bool, LayerModel)] {
        var out: [(Crystal, Bool, LayerModel)] = []
        for m in models where layers.contains(m.channel) {
            let reach = m.maxRadius * 3
            let x0 = Int32(floor((rect.min.x - reach) / m.cell)), x1 = Int32(floor((rect.max.x + reach) / m.cell))
            let y0 = Int32(floor((rect.min.y - reach) / m.cell)), y1 = Int32(floor((rect.max.y + reach) / m.cell))
            guard x1 >= x0, y1 >= y0, Int(x1 - x0) * Int(y1 - y0) < 200_000 else { continue }
            for cy in y0...y1 {
                for cx in x0...x1 {
                    for c in CrystalField.crystals(cx: cx, cy: cy, layer: m) {
                        let developed = m.formsDye(logE: map.logExposure(at: c.position, channel: m.channel), threshold: c.thresholdLogE)
                        if developed || showUnexposed { out.append((c, developed, m)) }
                    }
                }
            }
        }
        return out
    }

    private func spriteColor(_ m: LayerModel) -> Int { stock.type == .blackAndWhite ? 3 : m.channel }

    /// Opacity per cloud so a fully developed layer adds up to ~full brightness:
    /// mean overlap N = ρ · 2π · E[r²] clouds per point.
    private func cloudOpacity(_ m: LayerModel) -> Double {
        let rho = Float(m.count) / (m.cell * m.cell)
        let overlap = rho * 2 * .pi * m.radiusMean * m.radiusMean * exp(2 * m.spread * m.spread)
        return Double(min(1, 1.0 / max(overlap, 0.1)))
    }

    private func drawTop(ctx: inout GraphicsContext, size: CGSize, center: SIMD2<Float>, umPerPt: Float,
                         map: GrainMap, sprites: SpriteSet) {
        let half = SIMD2<Float>(Float(size.width), Float(size.height)) / 2 * umPerPt
        let list = crystals(in: (center - half, center + half), map: map)
        drawBackground(ctx: &ctx, size: size)
        ctx.blendMode = showNegative ? .multiply : .plusLighter
        for (c, developed, m) in list {
            let p = CGPoint(x: size.width / 2 + CGFloat((c.position.x - center.x) / umPerPt),
                            y: size.height / 2 + CGFloat((c.position.y - center.y) / umPerPt))
            if developed {
                let r = CGFloat(c.radius * 2.2 / umPerPt)
                ctx.opacity = cloudOpacity(m)
                ctx.draw(sprites.image(spriteColor(m), negative: showNegative),
                         in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            } else {
                let r = max(0.8, CGFloat(c.radius * 0.35 / umPerPt))
                var c2 = ctx
                c2.opacity = 1
                c2.blendMode = .normal
                c2.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)),
                        with: .color(showNegative ? .black.opacity(0.25) : .white.opacity(0.22)))
            }
        }
    }

    private func drawBackground(ctx: inout GraphicsContext, size: CGSize) {
        let bg: Color = showNegative ? Theme.color(stock.negativeMaskRGB) : .black
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(bg))
    }

    private var totalDepth: Float {
        (stock.layers.map { $0.depthMicrometers + $0.thicknessMicrometers / 2 }.max() ?? 20) + 2
    }

    private func drawSide(ctx: inout GraphicsContext, size: CGSize, center: SIMD2<Float>, umPerPt: Float,
                          map: GrainMap, sprites: SpriteSet) {
        drawBackground(ctx: &ctx, size: size)
        let halfW = Float(size.width) / 2 * umPerPt
        let band = (models.map(\.cell).max() ?? 8) * 0.6
        let list = crystals(in: (SIMD2(center.x - halfW, center.y - band), SIMD2(center.x + halfW, center.y + band)), map: map)
        let top = size.height * 0.22, bottom = size.height * 0.72
        let depthScale = Float(bottom - top) / totalDepth   // pt per µm (exaggerated)
        // Layer bands.
        for layer in stock.layers where layers.contains(layer.channel.rawValue) {
            let y0 = top + CGFloat((layer.depthMicrometers - layer.thicknessMicrometers / 2) * depthScale)
            let h = CGFloat(layer.thicknessMicrometers * depthScale)
            let col = Theme.color(layer.dyeDisplayRGB)
            ctx.fill(Path(CGRect(x: 0, y: y0, width: size.width, height: h)), with: .color(col.opacity(0.07)))
            ctx.draw(Text(layer.channel.label.uppercased() + " LAYER").font(Theme.mono(9, weight: .bold)).foregroundStyle(col.opacity(0.8)),
                     at: CGPoint(x: 14, y: y0 + 8), anchor: .leading)
        }
        ctx.fill(Path(CGRect(x: 0, y: bottom + 6, width: size.width, height: 30)), with: .color(Theme.panel))
        ctx.draw(Text("BASE · \(stock.halation.remjetFactor < 0.1 ? "NO ANTI-HALATION LAYER" : "ANTI-HALATION BACKING")")
            .font(Theme.mono(9, weight: .bold)).foregroundStyle(Theme.label), at: CGPoint(x: 14, y: bottom + 21), anchor: .leading)
        ctx.blendMode = showNegative ? .multiply : .plusLighter
        for (c, developed, m) in list {
            let x = size.width / 2 + CGFloat((c.position.x - center.x) / umPerPt)
            let depth = m.depth - m.thickness / 2 + c.depth * m.thickness
            let y = top + CGFloat(depth * depthScale)
            if developed {
                ctx.opacity = 0.75
                let rx = CGFloat(c.radius * 2.2 / umPerPt)
                let ry = max(2, min(rx, CGFloat(c.radius * 2.2 * depthScale * 0.5)))
                ctx.draw(sprites.image(spriteColor(m), negative: showNegative),
                         in: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry))
            } else {
                var c2 = ctx
                c2.opacity = 1
                c2.blendMode = .normal
                c2.fill(Path(ellipseIn: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4)), with: .color(.white.opacity(0.25)))
            }
        }
    }

    private func drawVolume(ctx: inout GraphicsContext, size: CGSize, center: SIMD2<Float>, umPerPt: Float,
                            map: GrainMap, sprites: SpriteSet, yaw: Double, pitch: Double) {
        drawBackground(ctx: &ctx, size: size)
        // Fixed cube of emulsion around the centre, sized to hold a few thousand crystals.
        let cell = models.map(\.cell).max() ?? 8
        let side = cell * 6
        let half = SIMD2<Float>(repeating: side / 2)
        let list = crystals(in: (center - half, center + half), map: map)
        let depthExaggeration: Float = 1.0
        let scale = Float(min(size.width, size.height)) * 0.62 / side
        let cy = Float(cos(yaw)), sy = Float(sin(yaw)), cp = Float(cos(pitch)), sp = Float(sin(pitch))
        func project(_ v: SIMD3<Float>) -> (CGPoint, Float) {
            // yaw around vertical axis (z), then tilt (pitch) around x.
            let x1 = v.x * cy - v.y * sy
            let y1 = v.x * sy + v.y * cy
            let z1 = v.z
            let y2 = y1 * cp - z1 * sp
            let z2 = y1 * sp + z1 * cp
            let persp = 1 / (1 + z2 * scale / 2200)
            return (CGPoint(x: size.width / 2 + CGFloat(x1 * scale * persp),
                            y: size.height * 0.52 + CGFloat(y2 * scale * persp)), persp)
        }
        // Emulsion block outline.
        let d = totalDepth * depthExaggeration
        let corners: [SIMD3<Float>] = [[-side / 2, -side / 2, 0], [side / 2, -side / 2, 0], [side / 2, side / 2, 0], [-side / 2, side / 2, 0],
                                       [-side / 2, -side / 2, -d], [side / 2, -side / 2, -d], [side / 2, side / 2, -d], [-side / 2, side / 2, -d]]
        let pts = corners.map { project($0).0 }
        var outline = Path()
        for (a, b) in [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)] {
            outline.move(to: pts[a]); outline.addLine(to: pts[b])
        }
        ctx.stroke(outline, with: .color(Theme.label.opacity(0.35)), lineWidth: 0.8)
        ctx.blendMode = showNegative ? .multiply : .plusLighter
        for (c, developed, m) in list {
            let depth = m.depth - m.thickness / 2 + c.depth * m.thickness
            let v = SIMD3<Float>(c.position.x - center.x, c.position.y - center.y, -depth * depthExaggeration)
            guard abs(v.x) <= side / 2, abs(v.y) <= side / 2 else { continue }
            let (p, persp) = project(v)
            if developed {
                ctx.opacity = 0.8
                let r = CGFloat(c.radius * 0.75 * scale * persp)
                ctx.draw(sprites.image(spriteColor(m), negative: showNegative),
                         in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            } else {
                var c2 = ctx
                c2.opacity = 1
                c2.blendMode = .normal
                c2.fill(Path(ellipseIn: CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2)), with: .color(.white.opacity(0.25)))
            }
        }
    }

    // MARK: Gestures

    private func panGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { g in
                if mode == .grain && (projection == .threeD) {
                    if rotateStart == nil { rotateStart = (yaw, pitch) }
                    yaw = rotateStart!.0 + Double(g.translation.width) / 140
                    pitch = min(1.5, max(0.1, rotateStart!.1 + Double(g.translation.height) / 200))
                    return
                }
                let c = center ?? filmSize / 2
                if panStart == nil { panStart = c }
                let umPerPt = filmSize.x / Float(size.width) / Float(zoom)
                var n = panStart! - SIMD2(Float(g.translation.width), Float(g.translation.height)) * umPerPt
                n = simd_clamp(n, .zero, filmSize)
                center = n
            }
            .onEnded { _ in
                panStart = nil
                rotateStart = nil
            }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { g in
                if zoomStart == nil { zoomStart = zoom }
                zoom = min(Self.maxZoom, max(1, zoomStart! * g.magnification))
            }
            .onEnded { _ in zoomStart = nil }
    }

    // MARK: Overlays

    private var overlays: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Color.black.opacity(0.8)))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 0.5))
                }
                .foregroundStyle(Theme.text)
                UnderlineTabs(items: Mode.allCases.map { ($0, $0.rawValue) }, selection: $mode)
                    .frame(width: 150)
                    .padding(.top, 8)
                    .padding(.horizontal, 6)
                    .background(Color.black.opacity(0.6))
                Spacer()
                dyeMenu
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            HStack(alignment: .top) {
                legend
                Spacer()
                minimap
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            Spacer()

            if loadFailed {
                TechLabel("No grain data for this version · develop again", color: Theme.amber)
                    .padding(8).background(Rectangle().fill(.black.opacity(0.6)))
            } else if mode == .grain && projection != .threeD && projection != .orbit,
                      estimatedCrystals(size: UIScreen.main.bounds.size, umPerPt: filmSize.x / Float(UIScreen.main.bounds.width) / Float(zoom)) > Self.maxCrystals {
                TechLabel("Zoom in to resolve dye clouds", color: Theme.amber)
                    .padding(8).background(Rectangle().fill(.black.opacity(0.6)))
            }

            HStack(alignment: .bottom) {
                scaleBar
                Spacer()
                VStack(spacing: 8) {
                    ValueText(text: "\(Int(zoom.rounded()))×", size: 18)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Rectangle().fill(.black.opacity(0.6)))
                    HStack(spacing: 8) {
                        roundButton("minus") { withAnimation(.easeOut(duration: 0.25)) { zoom = max(1, zoom / 2) } }
                        roundButton("plus") { withAnimation(.easeOut(duration: 0.25)) { zoom = min(Self.maxZoom, zoom * 2) } }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
    }

    private func roundButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .bold))
                .frame(width: 44, height: 44)
                .background(Circle().fill(Theme.panelHi.opacity(0.9)))
                .overlay(Circle().strokeBorder(Theme.stroke))
        }
        .foregroundStyle(Theme.text)
    }

    private var dyeMenu: some View {
        Menu {
            Section("View") {
                Picker("Projection", selection: $projection) {
                    ForEach(Projection.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            Section("Layers") {
                Button { layers = [0, 1, 2] } label: {
                    Label("All layers", systemImage: layers.count == 3 ? "checkmark" : "square.stack.3d.up")
                }
                if stock.type == .color {
                    ForEach([LayerChannel.red, .green, .blue], id: \.self) { ch in
                        Button {
                            layers = [ch.rawValue]
                        } label: {
                            Label(ch.label, systemImage: layers == [ch.rawValue] ? "checkmark" : "circle.fill")
                        }
                    }
                }
            }
            Section {
                Toggle("Show negative", isOn: $showNegative)
                Toggle("Show unexposed crystals", isOn: $showUnexposed)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "circle.hexagongrid.fill")
                Text("DYE CLOUDS").font(Theme.mono(10, weight: .bold))
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.8)))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.stroke, lineWidth: 0.5))
            .foregroundStyle(Theme.text)
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            TechLabel(mode == .grain ? "\(projection.rawValue) · \(stock.name)" : "Developed photo")
            ForEach(models.filter { layers.contains($0.channel) }, id: \.channel) { m in
                HStack(spacing: 6) {
                    Circle().fill(Theme.color(stock.layers.first { $0.channel.rawValue == m.channel }?.dyeDisplayRGB ?? [1, 1, 1]))
                        .frame(width: 8, height: 8)
                    Text(stock.type == .blackAndWhite ? "Silver" : LayerChannel(rawValue: m.channel)?.label ?? "")
                        .font(Theme.mono(10, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(String(format: "%.1f µm", m.radiusMean * 2))
                        .font(Theme.mono(10)).foregroundStyle(Theme.label)
                }
            }
        }
        .padding(8)
        .background(Rectangle().fill(.black.opacity(0.6)))
    }

    private var minimap: some View {
        let w: CGFloat = 92
        let aspect = CGFloat(filmSize.y / filmSize.x)
        let h = w * aspect
        let c = center ?? filmSize / 2
        let screen = UIScreen.main.bounds.size
        let visW = CGFloat(1 / zoom)
        let visH = CGFloat(Float(screen.height) / Float(screen.width) / Float(zoom)) / aspect
        return VStack(alignment: .trailing, spacing: 3) {
            ZStack(alignment: .topLeading) {
                if let image {
                    Image(uiImage: image).resizable().frame(width: w, height: h)
                } else {
                    Theme.panel.frame(width: w, height: h)
                }
                Rectangle()
                    .strokeBorder(Theme.amber, lineWidth: 1.5)
                    .frame(width: max(3, w * min(1, visW)), height: max(3, h * min(1, visH)))
                    .position(x: w * CGFloat(c.x / filmSize.x), y: h * CGFloat(c.y / filmSize.y))
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.stroke))
            TechLabel("Full frame")
        }
    }

    private var scaleBar: some View {
        let umPerPt = Double(filmSize.x) / Double(UIScreen.main.bounds.width) / zoom
        let candidates: [Double] = [0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000]
        let len = candidates.first { $0 / umPerPt >= 60 } ?? 10000
        let pts = len / umPerPt
        let label = len >= 1000 ? String(format: "%.0f mm", len / 1000) : (len < 1 ? String(format: "%.1f µm", len) : String(format: "%.0f µm", len))
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Theme.mono(11, weight: .bold)).foregroundStyle(Theme.text)
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.text).frame(width: pts, height: 3)
                Rectangle().fill(Theme.text).frame(width: 1.5, height: 10)
                Rectangle().fill(Theme.text).frame(width: 1.5, height: 10).offset(x: pts - 1.5)
            }
            TechLabel("36 × 24 mm film")
        }
        .padding(8)
        .background(Rectangle().fill(.black.opacity(0.6)))
    }
}

/// Pre-rendered soft gaussian sprites (positive RGB + B&W silver, and negative dye colours).
final class SpriteSet: @unchecked Sendable {
    static let shared = SpriteSet()
    private var positive: [Image] = []
    private var negative: [Image] = []

    init() {
        let pos: [UIColor] = [UIColor(red: 1, green: 0.16, blue: 0.10, alpha: 0.75),
                              UIColor(red: 0.18, green: 1, blue: 0.25, alpha: 0.75),
                              UIColor(red: 0.20, green: 0.38, blue: 1, alpha: 0.75),
                              UIColor(white: 0.95, alpha: 0.6)]
        let neg: [UIColor] = [UIColor(red: 0.10, green: 0.85, blue: 0.95, alpha: 0.8),   // cyan dye
                              UIColor(red: 0.95, green: 0.15, blue: 0.80, alpha: 0.8),   // magenta dye
                              UIColor(red: 0.98, green: 0.92, blue: 0.10, alpha: 0.8),   // yellow dye
                              UIColor(white: 0.15, alpha: 0.85)]                         // silver
        positive = pos.map { Image(uiImage: Self.sprite($0)) }
        negative = neg.map { Image(uiImage: Self.sprite($0, multiply: true)) }
    }

    func image(_ i: Int, negative neg: Bool) -> Image { neg ? negative[i] : positive[i] }

    private static func sprite(_ color: UIColor, multiply: Bool = false) -> UIImage {
        let size = CGSize(width: 64, height: 64)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            // Gaussian falloff sampled at r/R (R = 3σ).
            let stops: [(CGFloat, CGFloat)] = [0, 0.15, 0.3, 0.45, 0.6, 0.75, 0.9, 1].map { t in (t, t >= 1 ? 0 : exp(-pow(t * 2.2, 2) / 2)) }
            let colors: [CGColor] = stops.map { _, f in
                if multiply {
                    // Multiply blend: fade towards white (no effect) at the edge.
                    let k = f * a
                    return UIColor(red: 1 - (1 - r) * k, green: 1 - (1 - g) * k, blue: 1 - (1 - b) * k, alpha: 1).cgColor
                }
                return UIColor(red: r, green: g, blue: b, alpha: a * f).cgColor
            }
            let space = CGColorSpaceCreateDeviceRGB()
            if multiply {
                ctx.cgContext.setFillColor(UIColor.white.cgColor)
                ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
            }
            guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops.map(\.0)) else { return }
            ctx.cgContext.drawRadialGradient(gradient, startCenter: CGPoint(x: 32, y: 32), startRadius: 0,
                                             endCenter: CGPoint(x: 32, y: 32), endRadius: 32, options: [])
        }
    }
}
