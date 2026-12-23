import CoreImage
import Foundation
import Metal
import MetalPerformanceShaders
import os

struct DevelopRequest: Sendable {
    var sourceURL: URL
    var stock: FilmStock
    var parameters: DevelopmentParameters
    var longEdge: Int
    var outputJPEG: URL?
    var outputTIFF: URL?
    var outputNegative: URL?
    var outputGrainData: URL?
    var outputThumbnail: URL?
    /// Centre crop of the source (digital zoom recorded at capture).
    var cropZoom: Float = 1
}

struct DevelopResult: Sendable {
    var longEdge: Int
    var micrometersPerPixel: Float
    var width: Int
    var height: Int
}

enum DevelopError: LocalizedError {
    case noMetal
    case cancelled
    case restartFast
    case gpu(String)

    var errorDescription: String? {
        switch self {
        case .noMetal: "Metal is not available on this device."
        case .cancelled: "Development cancelled."
        case .restartFast: "Restarting with fast develop."
        case .gpu(let s): "GPU error: \(s)"
        }
    }
}

/// Thread-safe flags the queue uses to steer a running development.
final class DevelopControl: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: State())

    struct State {
        var paused = false
        var cancelled = false
        var fastRequested = false
        var suspended = false   // app in background
        var wasInterrupted = false
    }

    let isFast: Bool
    let onProgress: @Sendable (Double, String) -> Void
    let onThermalTick: @Sendable (ThermalLevel, Double) -> Void

    init(isFast: Bool,
         onProgress: @escaping @Sendable (Double, String) -> Void,
         onThermalTick: @escaping @Sendable (ThermalLevel, Double) -> Void) {
        self.isFast = isFast
        self.onProgress = onProgress
        self.onThermalTick = onThermalTick
    }

    var state: State { lock.withLock { $0 } }
    func update(_ body: @Sendable (inout State) -> Void) { lock.withLock { body(&$0) } }

    /// Called between tiles: honours pause, cancel, fast-develop, background and heat.
    func checkpoint() async throws {
        while true {
            let s = state
            if s.cancelled || Task.isCancelled { throw DevelopError.cancelled }
            if s.fastRequested && !isFast { throw DevelopError.restartFast }
            let thermal = ThermalLevel(ProcessInfo.processInfo.thermalState)
            if s.paused || s.suspended || thermal == .critical {
                update { $0.wasInterrupted = true }
                try? await Task.sleep(for: .milliseconds(250))
                continue
            }
            if thermal == .serious {
                // Throttle to let the device cool down.
                try? await Task.sleep(for: .milliseconds(120))
            }
            return
        }
    }
}

/// The physically motivated development pipeline (stages 0–6), tile based on Metal.
final class FilmDeveloper: @unchecked Sendable {
    static let shared = try? FilmDeveloper()

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let ciContext: CIContext
    private let exposePSO: MTLComputePipelineState
    private let maskPSO: MTLComputePipelineState
    private let combinePSO: MTLComputePipelineState
    private let addHalationPSO: MTLComputePipelineState
    private let developPSO: MTLComputePipelineState
    private let scatterPSO: MTLComputePipelineState
    private let activityPSO: MTLComputePipelineState
    private let inhibitPSO: MTLComputePipelineState
    private let scanPSO: MTLComputePipelineState
    private let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private let p3Space = CGColorSpace(name: CGColorSpace.displayP3)!
    private let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static let tileSize = 512
    static let scannerSigmaMicrometers: Float = 5

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw DevelopError.noMetal
        }
        self.device = device
        self.queue = queue
        ciContext = CIContext(mtlDevice: device, options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
        ])
        let library = try device.makeDefaultLibrary(bundle: Bundle(for: FilmDeveloper.self))
        func pso(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else { throw DevelopError.gpu("missing \(name)") }
            return try device.makeComputePipelineState(function: fn)
        }
        exposePSO = try pso("exposeKernel")
        maskPSO = try pso("highlightMaskKernel")
        combinePSO = try pso("halationCombineKernel")
        addHalationPSO = try pso("addHalationKernel")
        developPSO = try pso("developKernel")
        scatterPSO = try pso("scatterKernel")
        activityPSO = try pso("activityKernel")
        inhibitPSO = try pso("inhibitKernel")
        scanPSO = try pso("scanKernel")
    }

    // MARK: - Public

    func develop(_ req: DevelopRequest, control: DevelopControl) async throws -> DevelopResult {
        let stock = req.stock
        let params = req.parameters
        let mono = stock.isMono
        var lastTick = Date()
        func tickThermal() {
            let now = Date()
            control.onThermalTick(ThermalLevel(ProcessInfo.processInfo.thermalState), now.timeIntervalSince(lastTick))
            lastTick = now
        }
        // Paused / throttled time is not counted as development time.
        func checkpoint() async throws {
            tickThermal()
            try await control.checkpoint()
            lastTick = Date()
        }

        // Stage 0 — decode to linear scene RGB.
        control.onProgress(0.01, "Reading original")
        try await checkpoint()
        let linear = try SourceLoader.linearImage(url: req.sourceURL, maxLongEdge: req.longEdge,
                                                  lightAdaptation: params.lightAdaptation,
                                                  filmKelvin: stock.colorTemperatureKelvin,
                                                  cropZoom: req.cropZoom)
        let width = Int(linear.extent.width), height = Int(linear.extent.height)
        let longEdge = max(width, height)
        let umPerPx = FilmFormat.micrometersPerPixel(longEdgePixels: longEdge)
        let srcTex = try makeTexture(width, height)
        try uploadCIImage(linear, to: srcTex)
        tickThermal()
        control.onProgress(0.08, "Exposing emulsion")
        try await checkpoint()

        // Stage 1 — spectral approximation → per-layer exposure.
        let exposureTex = try makeTexture(width, height)
        let balance = mono ? SIMD3<Float>(repeating: 1) : FilmMath.stockBalanceGains(stockKelvin: stock.colorTemperatureKelvin)
        var eu = ExposeUniforms(matrix: stock.sensitivityMatrix.simd,
                                gains: balance,
                                // Rated at ISO·2^push: the emulsion gets that much less light.
                                exposureScale: pow(2, params.exposureEV - params.pushStops) / 0.18,
                                mono: mono ? 1 : 0)
        try await runCompute { enc in
            enc.setComputePipelineState(self.exposePSO)
            enc.setTexture(srcTex, index: 0)
            enc.setTexture(exposureTex, index: 1)
            enc.setBytes(&eu, length: MemoryLayout<ExposeUniforms>.stride, index: 0)
            self.dispatch(enc, self.exposePSO, width, height)
        }

        // Stage 4 — halation & back-reflection, added *before* development.
        control.onProgress(0.11, "Halation")
        try await checkpoint()
        let etotTex = srcTex // reuse: source no longer needed
        try await applyHalation(exposure: exposureTex, into: etotTex, stock: stock, params: params,
                                umPerPx: umPerPx, mono: mono)
        tickThermal()

        // Stage 2 — scatter in the emulsion and development inhibitors.
        let layers = stock.layerModels(params)
        let latentTex = exposureTex // reuse: what the crystals finally see
        try await applyEmulsionOptics(exposure: etotTex, into: latentTex, layers: layers, optics: stock.optics, params: params,
                                      umPerPx: umPerPx, mono: mono)
        tickThermal()

        // Stage 3 — stochastic development, tile by tile.
        let densityTex = etotTex // reuse
        var gpuLayers: [LayerGPU] = layers.map(LayerGPU.init)
        while gpuLayers.count < 3 { gpuLayers.append(.empty) }
        // Each pixel integrates the film through the scanner optics: pixel box (≈ gaussian σ 0.42 px)
        // convolved with the scanner lens PSF (σ ≈ 5 µm). This is optics, not added blur/grain.
        let pixelSigma = sqrt(pow(umPerPx * 0.42, 2) + pow(Self.scannerSigmaMicrometers, 2))
        // Coarse pixels gather many more crystals each: smaller tiles keep GPU jobs short.
        let tile = umPerPx > 12 ? Self.tileSize / 2 : Self.tileSize
        let tilesX = (width + tile - 1) / tile, tilesY = (height + tile - 1) / tile
        let total = tilesX * tilesY
        var done = 0
        for ty in 0..<tilesY {
            for tx in 0..<tilesX {
                try await checkpoint()
                var du = DevelopUniforms(
                    umPerPixel: umPerPx, pixelSigma: pixelSigma,
                    origin: SIMD2(UInt32(tx * tile), UInt32(ty * tile)),
                    imageSize: SIMD2(UInt32(width), UInt32(height)),
                    layerCount: UInt32(layers.count), mono: mono ? 1 : 0,
                    layers: (gpuLayers[0], gpuLayers[1], gpuLayers[2]))
                let tw = min(tile, width - tx * tile), th = min(tile, height - ty * tile)
                try await runCompute { enc in
                    enc.setComputePipelineState(self.developPSO)
                    enc.setTexture(latentTex, index: 0)
                    enc.setTexture(densityTex, index: 1)
                    enc.setBytes(&du, length: MemoryLayout<DevelopUniforms>.stride, index: 0)
                    self.dispatch(enc, self.developPSO, tw, th)
                }
                done += 1
                tickThermal()
                control.onProgress(0.14 + 0.78 * Double(done) / Double(total),
                                   "Developing dye clouds \(done)/\(total)")
            }
        }

        // Grain data for the microscope: total exposure at reduced resolution.
        if let grainURL = req.outputGrainData {
            try await writeGrainData(latentTex, to: grainURL, umPerPx: umPerPx)
        }

        // Stage 5 + 6 — negative and scan.
        control.onProgress(0.93, "Scanning negative")
        try await checkpoint()
        let positiveTex = latentTex // reuse
        let negativeTex = try makeTexture(width, height)
        var su = ScanModel.uniforms(stock: stock, parameters: params)
        // Colour channels as the lab scanner/paper resolves them: density smoothed over
        // ~30 µm on the film, computed at half resolution (colour needs no more).
        let hw = max(1, width / 2), hh = max(1, height / 2)
        let chromaSigmaPx = Paper.chromaSpreadMicrometers / (umPerPx * 2)
        let smoothTex = try makeTexture(hw, hh)
        if !mono, chromaSigmaPx >= 0.35 {
            guard let cb = queue.makeCommandBuffer() else { throw DevelopError.gpu("no command buffer") }
            let half = try makeTexture(hw, hh)
            MPSImageBilinearScale(device: device).encode(commandBuffer: cb, sourceTexture: densityTex, destinationTexture: half)
            let blur = MPSImageGaussianBlur(device: device, sigma: chromaSigmaPx)
            blur.edgeMode = .clamp
            blur.encode(commandBuffer: cb, sourceTexture: half, destinationTexture: smoothTex)
            try await commit(cb)
            su.chroma = 1
        }
        try await runCompute { enc in
            enc.setComputePipelineState(self.scanPSO)
            enc.setTexture(densityTex, index: 0)
            enc.setTexture(positiveTex, index: 1)
            enc.setTexture(negativeTex, index: 2)
            enc.setTexture(smoothTex, index: 3)
            enc.setBytes(&su, length: MemoryLayout<ScanUniforms>.stride, index: 0)
            self.dispatch(enc, self.scanPSO, width, height)
        }
        tickThermal()

        control.onProgress(0.97, "Writing files")
        let positive = try downloadCIImage(positiveTex)
        if let url = req.outputJPEG {
            try ciContext.writeJPEGRepresentation(of: positive, to: url, colorSpace: p3Space,
                                                  options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.93])
        }
        if let url = req.outputTIFF {
            try ciContext.writeTIFFRepresentation(of: positive, to: url, format: .RGBA16, colorSpace: p3Space)
        }
        if let url = req.outputThumbnail {
            let s = 600 / CGFloat(longEdge)
            let small = positive.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1.0])
            try ciContext.writeJPEGRepresentation(of: small, to: url, colorSpace: srgbSpace,
                                                  options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.85])
        }
        if let url = req.outputNegative {
            let negative = try downloadCIImage(negativeTex)
            let s = min(1, 1600 / CGFloat(longEdge))
            let small = negative.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1.0])
            try ciContext.writeJPEGRepresentation(of: small, to: url, colorSpace: srgbSpace,
                                                  options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.88])
        }
        tickThermal()
        control.onProgress(1, "Done")
        return DevelopResult(longEdge: longEdge, micrometersPerPixel: umPerPx, width: width, height: height)
    }

    /// Synchronous helper for tests: runs the pipeline on a CIImage already in linear space.
    /// Decodes a source once into a small scene-linear EXR, so look previews do not
    /// decode the full RAW for every change.
    func makePreviewProxy(source: URL, longEdge: Int, lightAdaptation: Float, filmKelvin: Float,
                          cropZoom: Float = 1, to url: URL) throws {
        let linear = try SourceLoader.linearImage(url: source, maxLongEdge: longEdge,
                                                  lightAdaptation: lightAdaptation, filmKelvin: filmKelvin,
                                                  cropZoom: cropZoom)
        try writeLinearProxy(linear, to: url)
    }

    /// Half-float linear TIFF. (OpenEXR written by Core Image came out as NaN on iPad.)
    func writeLinearProxy(_ image: CIImage, to url: URL) throws {
        try ciContext.writeTIFFRepresentation(of: image, to: url, format: .RGBAh, colorSpace: linearSpace)
    }

    func developForTest(linear: CIImage, stock: FilmStock, parameters: DevelopmentParameters) async throws -> [SIMD4<Float>] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        try writeLinearProxy(linear, to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let control = DevelopControl(isFast: false, onProgress: { _, _ in }, onThermalTick: { _, _ in })
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        defer { try? FileManager.default.removeItem(at: out) }
        let req = DevelopRequest(sourceURL: tmp, stock: stock, parameters: parameters,
                                 longEdge: Int(max(linear.extent.width, linear.extent.height)), outputTIFF: out)
        _ = try await develop(req, control: control)
        return try readPixels(url: out)
    }

    func readPixels(url: URL) throws -> [SIMD4<Float>] {
        guard let img = CIImage(contentsOf: url) else { return [] }
        let w = Int(img.extent.width), h = Int(img.extent.height)
        var buf = [SIMD4<Float>](repeating: .zero, count: w * h)
        buf.withUnsafeMutableBytes { ptr in
            ciContext.render(img, toBitmap: ptr.baseAddress!, rowBytes: w * 16, bounds: img.extent,
                             format: .RGBAf, colorSpace: linearSpace)
        }
        return buf
    }

    // MARK: - Halation

    private func applyHalation(exposure: MTLTexture, into dst: MTLTexture, stock: FilmStock,
                               params: DevelopmentParameters, umPerPx: Float, mono: Bool) async throws {
        let h = stock.halation
        let factor = 4
        let lw = max(1, (exposure.width + factor - 1) / factor)
        let lh = max(1, (exposure.height + factor - 1) / factor)
        let mask = try makeTexture(lw, lh)
        let blurs = try (0..<3).map { _ in try makeTexture(lw, lh) }
        let combined = try makeTexture(lw, lh)
        let weights = h.radiusWeights / max(h.radiusWeights.sum(), 1e-6)
        var hu = HalationUniforms(layerWeights: h.layerWeights.simd,
                                  radiusWeights: weights,
                                  threshold: h.threshold,
                                  strength: h.strength * params.halationScale,
                                  factor: UInt32(factor))
        let lowUmPerPx = umPerPx * Float(factor)
        guard let cb = queue.makeCommandBuffer() else { throw DevelopError.gpu("no command buffer") }
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(maskPSO)
            enc.setTexture(exposure, index: 0)
            enc.setTexture(mask, index: 1)
            enc.setBytes(&hu, length: MemoryLayout<HalationUniforms>.stride, index: 0)
            dispatch(enc, maskPSO, lw, lh)
            enc.endEncoding()
        }
        for i in 0..<3 {
            let sigmaPx = max(0.5, h.radiiMicrometers[i] / lowUmPerPx)
            let blur = MPSImageGaussianBlur(device: device, sigma: sigmaPx)
            blur.edgeMode = .clamp
            blur.encode(commandBuffer: cb, sourceTexture: mask, destinationTexture: blurs[i])
        }
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(combinePSO)
            enc.setTexture(blurs[0], index: 0)
            enc.setTexture(blurs[1], index: 1)
            enc.setTexture(blurs[2], index: 2)
            enc.setTexture(combined, index: 3)
            enc.setBytes(&hu, length: MemoryLayout<HalationUniforms>.stride, index: 0)
            dispatch(enc, combinePSO, lw, lh)
            enc.endEncoding()
        }
        var monoFlag: UInt32 = mono ? 1 : 0
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(addHalationPSO)
            enc.setTexture(exposure, index: 0)
            enc.setTexture(combined, index: 1)
            enc.setTexture(dst, index: 2)
            enc.setBytes(&monoFlag, length: 4, index: 0)
            dispatch(enc, addHalationPSO, dst.width, dst.height)
            enc.endEncoding()
        }
        try await commit(cb)
    }

    // MARK: - Emulsion optics

    /// Scatter (exposure is overwritten as scratch) and inhibitors → `dst`.
    private func applyEmulsionOptics(exposure: MTLTexture, into dst: MTLTexture, layers: [LayerModel], optics: MeasuredOptics?,
                                     params: DevelopmentParameters, umPerPx: Float, mono: Bool) async throws {
        var sigma = SIMD3<Float>(repeating: 0)
        for l in layers { sigma[l.channel] = EmulsionOptics.scatterSigma(depth: l.depth) / umPerPx }
        if mono { sigma = SIMD3(repeating: sigma.max()) }
        guard let cb = queue.makeCommandBuffer() else { throw DevelopError.gpu("no command buffer") }
        func encode(_ pso: MTLComputePipelineState, _ textures: [MTLTexture], _ w: Int, _ h: Int,
                    _ bind: (MTLComputeCommandEncoder) -> Void) {
            guard let enc = cb.makeComputeCommandEncoder() else { return }
            enc.setComputePipelineState(pso)
            for (i, t) in textures.enumerated() { enc.setTexture(t, index: i) }
            bind(enc)
            dispatch(enc, pso, w, h)
            enc.endEncoding()
        }
        let w = exposure.width, h = exposure.height
        for (src, out, step) in [(exposure, dst, SIMD2<Int32>(1, 0)), (dst, exposure, SIMD2<Int32>(0, 1))] {
            var su = ScatterUniforms(sigmaPx: sigma, step: step, radius: Int32(max(1, (3 * sigma.max()).rounded(.up))))
            if let optics {
                for c in 0..<3 { su.decay[c] = EmulsionOptics.scatterDecay(length: optics.scatterLength[c], umPerPx: umPerPx) }
                su.radius = Int32(max(1, min(24, (log(0.002) / log(max(su.decay.max(), 1e-4))).rounded(.up))))
            }
            encode(scatterPSO, [src, out], w, h) { $0.setBytes(&su, length: MemoryLayout<ScatterUniforms>.stride, index: 0) }
        }

        // One activity curve for all records: a neutral grey releases the same inhibitor in
        // every layer and stays neutral.
        let n = Float(max(1, layers.count)), amount = max(0, params.edgeEffect)
        var iu = InhibitUniforms(mu: layers.map(\.overallMu).reduce(0, +) / n,
                                 sigma: layers.map(\.overallSigma).reduce(0, +) / n,
                                 own: amount * (optics?.own ?? (mono ? EmulsionOptics.ownMono : EmulsionOptics.own)),
                                 cross: mono ? 0 : amount * (optics?.cross ?? EmulsionOptics.cross))
        // The inhibitor is smooth: half resolution is enough while its spread covers several pixels.
        let f = umPerPx < 6 ? 2 : 1
        let act = try makeTexture(max(1, w / f), max(1, h / f)), spread = try makeTexture(act.width, act.height)
        let len = MemoryLayout<InhibitUniforms>.stride
        encode(activityPSO, [exposure, act], act.width, act.height) { $0.setBytes(&iu, length: len, index: 0) }
        let blur = MPSImageGaussianBlur(device: device, sigma: (optics?.inhibitorSpread ?? EmulsionOptics.inhibitorSpread) / (umPerPx * Float(f)))
        blur.edgeMode = .clamp
        blur.encode(commandBuffer: cb, sourceTexture: act, destinationTexture: spread)
        encode(inhibitPSO, [exposure, spread, dst], w, h) { $0.setBytes(&iu, length: len, index: 0) }
        try await commit(cb)
    }

    // MARK: - Grain data (microscope)

    /// File layout: "FPGD", version, width, height, µm per map pixel, then Float16 RGBA.
    private func writeGrainData(_ tex: MTLTexture, to url: URL, umPerPx: Float) async throws {
        let maxEdge = 1024
        let scale = min(1, Double(maxEdge) / Double(max(tex.width, tex.height)))
        let w = max(1, Int(Double(tex.width) * scale)), h = max(1, Int(Double(tex.height) * scale))
        let small = try makeTexture(w, h, shared: true)
        guard let cb = queue.makeCommandBuffer() else { return }
        let scaler = MPSImageBilinearScale(device: device)
        scaler.encode(commandBuffer: cb, sourceTexture: tex, destinationTexture: small)
        try await commit(cb)
        var data = Data()
        func append<T>(_ v: T) { withUnsafeBytes(of: v) { data.append(contentsOf: $0) } }
        append(UInt32(0x4650_4744))
        append(UInt32(1))
        append(UInt32(w))
        append(UInt32(h))
        append(umPerPx * Float(tex.width) / Float(w))
        var pixels = [UInt16](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { ptr in
            small.getBytes(ptr.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        pixels.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Texture helpers

    private func makeTexture(_ w: Int, _ h: Int, shared: Bool = false) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw DevelopError.gpu("texture \(w)×\(h)") }
        return t
    }

    /// CPU round trip keeps orientation unambiguous (row 0 = top of the image).
    private func uploadCIImage(_ image: CIImage, to tex: MTLTexture) throws {
        let w = tex.width, h = tex.height
        let rowBytes = w * 8
        var buffer = [UInt16](repeating: 0, count: w * h * 4)
        buffer.withUnsafeMutableBytes { ptr in
            ciContext.render(image, toBitmap: ptr.baseAddress!, rowBytes: rowBytes,
                             bounds: CGRect(x: 0, y: 0, width: w, height: h),
                             format: .RGBAh, colorSpace: linearSpace)
            tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: ptr.baseAddress!, bytesPerRow: rowBytes)
        }
    }

    private func downloadCIImage(_ tex: MTLTexture) throws -> CIImage {
        let w = tex.width, h = tex.height
        let rowBytes = w * 8
        var data = Data(count: rowBytes * h)
        data.withUnsafeMutableBytes { ptr in
            tex.getBytes(ptr.baseAddress!, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        return CIImage(bitmapData: data, bytesPerRow: rowBytes, size: CGSize(width: w, height: h),
                       format: .RGBAh, colorSpace: linearSpace)
    }

    private func dispatch(_ enc: MTLComputeCommandEncoder, _ pso: MTLComputePipelineState, _ w: Int, _ h: Int) {
        let tw = pso.threadExecutionWidth
        let th = max(1, pso.maxTotalThreadsPerThreadgroup / tw)
        let tg = MTLSize(width: tw, height: th, depth: 1)
        let groups = MTLSize(width: (w + tw - 1) / tw, height: (h + th - 1) / th, depth: 1)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: tg)
    }

    private func runCompute(_ body: (MTLComputeCommandEncoder) -> Void) async throws {
        guard let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else {
            throw DevelopError.gpu("no encoder")
        }
        body(enc)
        enc.endEncoding()
        try await commit(cb)
    }

    private func commit(_ cb: MTLCommandBuffer) async throws {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            cb.addCompletedHandler { _ in c.resume() }
            cb.commit()
        }
        if let err = cb.error { throw DevelopError.gpu(err.localizedDescription) }
    }
}
