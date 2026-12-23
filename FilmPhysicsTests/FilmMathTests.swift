import CoreImage
import Foundation
import Testing
import simd
@testable import FilmPhysics

struct FilmMathTests {
    @Test func sensitivityMatrixTransformsKnownValues() {
        let m = Matrix3x3([1, 2, 3], [0, 1, 0], [0.5, 0, 0.5])
        #expect(m.apply([1, 1, 1]) == SIMD3<Float>(6, 1, 1))
        #expect(m.apply([0, 0, 0]) == .zero)
        // The simd form used by Metal must agree with the row form.
        let v = SIMD3<Float>(0.2, 0.5, 0.9)
        let a = m.apply(v), b = m.simd * v
        #expect(simd_distance(a, b) < 1e-5)
        // Grey stays roughly grey for every stock (rows sum ≈ 1).
        for stock in FilmStock.all {
            let g = stock.sensitivityMatrix.apply([0.18, 0.18, 0.18])
            #expect(abs(g.x - 0.18) < 0.03 && abs(g.y - 0.18) < 0.03 && abs(g.z - 0.18) < 0.03)
        }
    }

    @Test func characteristicCurveIsMonotoneAndBounded() {
        for stock in FilmStock.all {
            for layer in stock.layers {
                var last: Float = -1
                for i in 0...200 {
                    let logE = -4 + Float(i) * 0.04
                    let d = FilmMath.expectedDensity(logE: logE, curve: layer.curve)
                    #expect(d >= last - 1e-6)
                    #expect(d >= layer.curve.dMin - 1e-5 && d <= layer.curve.dMax + 1e-5)
                    last = d
                }
                // Slope at the speed point equals gamma (curves of a single crystal population).
                guard layer.curve.fast == nil else { continue }
                let c = layer.curve
                let h: Float = 0.001
                let slope = (FilmMath.expectedDensity(logE: c.speedLogE + h, curve: c)
                    - FilmMath.expectedDensity(logE: c.speedLogE - h, curve: c)) / (2 * h)
                #expect(abs(slope - c.gamma) < 0.01)
            }
        }
    }

    @Test func halationPSFIsNormalisedAndColourDependent() {
        let h = FilmStock.ember640T.halation
        // Numeric radial integral ∫ psf(r) 2πr dr ≈ 1.
        var integral: Float = 0
        let dr: Float = 1
        var r: Float = 0.5
        while r < 4000 {
            integral += FilmMath.halationPSF(radius: r, parameters: h) * 2 * .pi * r * dr
            r += dr
        }
        #expect(abs(integral - 1) < 0.01)
        // Normal stock: red receives most reflected light; inverse stock: blue.
        let normal = FilmStock.ember640T.halation.layerWeights.apply([1, 1, 1])
        let inverse = FilmStock.inverse640T.halation.layerWeights.apply([1, 1, 1])
        #expect(normal.x > normal.y && normal.y > normal.z)
        #expect(inverse.z > inverse.y && inverse.y > inverse.x)
    }

    @Test func sameSeedSameCrystals() {
        let layer = FilmStock.ember640T.layers[0]
        let a = LayerModel(layer: layer, grainScale: 1, seed: 42)
        let b = LayerModel(layer: layer, grainScale: 1, seed: 42)
        let c = LayerModel(layer: layer, grainScale: 1, seed: 43)
        var different = 0
        for cy in Int32(-5)...5 {
            for cx in Int32(-5)...5 {
                let ca = CrystalField.crystals(cx: cx, cy: cy, layer: a)
                let cb = CrystalField.crystals(cx: cx, cy: cy, layer: b)
                let cc = CrystalField.crystals(cx: cx, cy: cy, layer: c)
                for (x, y) in zip(ca, cb) {
                    #expect(x.position == y.position)
                    #expect(x.radius == y.radius)
                    #expect(x.thresholdLogE == y.thresholdLogE)
                }
                if ca[0].position != cc[0].position { different += 1 }
            }
        }
        #expect(different > 100)
    }

    @Test func higherExposureIncreasesDevelopmentProbability() {
        let curve = FilmStock.ember640T.layers[1].curve
        var last: Float = 0
        for logE in stride(from: Float(-3), through: 2, by: 0.25) {
            let p = FilmMath.developProbability(logE: logE, curve: curve)
            #expect(p >= last)
            last = p
        }
        // Empirically from the crystal field: fraction of developed crystals rises with exposure.
        let model = LayerModel(layer: FilmStock.ember640T.layers[1], grainScale: 1, seed: 7)
        func fraction(_ logE: Float) -> Float {
            var dev = 0, total = 0
            for cy in Int32(0)..<40 {
                for cx in Int32(0)..<40 {
                    for c in CrystalField.crystals(cx: cx, cy: cy, layer: model) {
                        total += 1
                        if logE >= c.thresholdLogE { dev += 1 }
                    }
                }
            }
            return Float(dev) / Float(total)
        }
        let low = fraction(-1), mid = fraction(0), high = fraction(1)
        #expect(low < mid && mid < high)
        #expect(abs(mid - FilmMath.developProbability(logE: 0, curve: model.asCurve)) < 0.06)
    }

    @Test func densityFollowsCurveOnAverage() {
        let layer = FilmStock.ember640T.layers[1]
        let model = LayerModel(layer: layer, grainScale: 1, seed: 99)
        for logE: Float in [-1.0, 0.0, 1.0] {
            var sum: Float = 0
            let n = 300
            for i in 0..<n {
                let p = SIMD2<Float>(Float(i % 20) * 37.3, Float(i / 20) * 41.7)
                sum += CrystalField.density(at: p, layer: model, pixelSigma: 4, logExposure: { _ in logE })
            }
            let mean = sum / Float(n)
            let expected = FilmMath.expectedDensity(logE: logE, curve: layer.curve)
            #expect(abs(mean - expected) < 0.12, "logE \(logE): mean \(mean) expected \(expected)")
        }
    }

    @Test func moreSheetsReduceGrainButKeepTheMean() {
        func stats(sheets: Float) -> (mean: Float, sd: Float) {
            var layer = FilmStock.ember640T.layers[1]
            layer.grainSheets = sheets
            let model = LayerModel(layer: layer, grainScale: 1, seed: 7)
            var v: [Float] = []
            for i in 0..<400 {
                let p = SIMD2<Float>(Float(i % 20) * 23.1, Float(i / 20) * 19.7)
                v.append(CrystalField.density(at: p, layer: model, pixelSigma: 5, logExposure: { _ in 0 }))
            }
            let m = v.reduce(0, +) / Float(v.count)
            let sd = sqrt(v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Float(v.count))
            return (m, sd)
        }
        let one = stats(sheets: 1), sixteen = stats(sheets: 16)
        #expect(abs(one.mean - sixteen.mean) < 0.05)
        #expect(abs(sixteen.sd / one.sd - 0.25) < 0.03)
    }

    @Test func grainVariesBetweenShadowsAndHighlights() {
        let layer = FilmStock.ember640T.layers[1]
        let model = LayerModel(layer: layer, grainScale: 1, seed: 5)
        func relativeNoise(_ logE: Float) -> Float {
            var values: [Float] = []
            for i in 0..<400 {
                let p = SIMD2<Float>(Float(i % 20) * 9, Float(i / 20) * 9)
                values.append(CrystalField.density(at: p, layer: model, pixelSigma: 3.8, logExposure: { _ in logE }) - layer.curve.dMin)
            }
            let mean = values.reduce(0, +) / Float(values.count)
            let variance = values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(values.count)
            return sqrt(variance) / max(mean, 1e-4)
        }
        // Sparse clouds in the shadows are relatively much noisier than saturated highlights.
        #expect(relativeNoise(-2) > relativeNoise(2) * 1.5)
    }

    @Test func negativeAndScanInversionAreConsistent() {
        let stock = FilmStock.ember640T
        let params = DevelopmentParameters.defaults(for: stock, seed: 1)
        let u = ScanModel.uniforms(stock: stock, parameters: params)
        // More exposure → more density → brighter positive, per channel.
        var last = SIMD3<Float>(repeating: -1)
        for logE in stride(from: Float(-2), through: 1.5, by: 0.25) {
            let D = SIMD3<Float>(LayerChannel.allCases.map { FilmMath.expectedDensity(logE: logE, curve: stock.layer($0).curve) })
            let out = ScanModel.scan(density: D, uniforms: u)
            #expect(out.x >= last.x && out.y >= last.y && out.z >= last.z)
            last = out
        }
        // Mid grey scans to a mid tone and stays close to neutral at the stock's own balance.
        let Dmid = SIMD3<Float>(LayerChannel.allCases.map { FilmMath.expectedDensity(logE: 0, curve: stock.layer($0).curve) })
        let mid = ScanModel.scan(density: Dmid, uniforms: u)
        #expect(mid.y > 0.08 && mid.y < 0.45)
        #expect(abs(mid.x - mid.y) < 0.06 && abs(mid.z - mid.y) < 0.06)
    }

    @Test func whiteBalanceGainsBehave() {
        let same = FilmMath.whiteBalanceGains(stockKelvin: 3200, targetKelvin: 3200)
        #expect(simd_distance(same, SIMD3(repeating: 1)) < 1e-4)
        // Correcting a tungsten stock for daylight reduces blue relative to red.
        let day = FilmMath.whiteBalanceGains(stockKelvin: 3200, targetKelvin: 5500)
        #expect(day.z < day.x)
        let warm = FilmMath.blackBodyLinearRGB(kelvin: 2500), cold = FilmMath.blackBodyLinearRGB(kelvin: 7500)
        #expect(warm.x > warm.z && cold.z > cold.x)
    }

    @Test func queueStateSurvivesSerialization() throws {
        let stock = FilmStock.inverse640T
        var v = DevelopmentVersion(id: UUID(), createdAt: .now, parameters: .defaults(for: stock, seed: 1234), status: .developing)
        v.thermalSamples = [ThermalSample(level: .fair, seconds: 3.5)]
        let f = FrameRecord(id: UUID(), createdAt: .now, sourceType: .importedRAW, originalFileName: "x.dng",
                            thumbnailFileName: nil, filmStockID: stock.id, versions: [v], exif: nil)
        let data = try JSONEncoder().encode([f])
        let back = try JSONDecoder().decode([FrameRecord].self, from: data)
        #expect(back == [f])

        var stats = DevelopmentStats()
        stats.addRun(DevelopmentRun(duration: 30, megapixels: 12, fractions: [.nominal: 1], date: .now))
        stats.addRun(DevelopmentRun(duration: 60, megapixels: 12, fractions: [.nominal: 0.5, .serious: 0.5], date: .now))
        let s2 = try JSONDecoder().decode(DevelopmentStats.self, from: JSONEncoder().encode(stats))
        // Nominal: (30·1 + 60·0.5) / 1.5 = 40
        #expect(abs((s2.averageDuration(for: .nominal) ?? 0) - 40) < 1e-6)
        #expect(abs((s2.averageDuration(for: .serious) ?? 0) - 60) < 1e-6)
        #expect(s2.averageDuration(for: .critical) == nil)
    }

    @MainActor
    @Test func storeResumesInterruptedJobs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FrameStore(root: dir)
        let src = dir.appendingPathComponent("src.jpg")
        try FilmTestImages.jpeg(width: 64, height: 48).write(to: src)
        let rec = try store.addFrame(copying: src, sourceType: .importedJPEG, stock: .ember640T)
        store.updateVersion(frameID: rec.id, versionID: rec.versions[0].id) { $0.status = .developing }
        let reopened = FrameStore(root: dir)
        #expect(reopened.frames.count == 1)
        #expect(reopened.frames[0].versions[0].status == .queued)
        #expect(reopened.frames[0].versions[0].interruptions == 1)
    }
}

extension LayerModel {
    var asCurve: CharacteristicCurve {
        CharacteristicCurve(dMin: dMin, dMax: dMin + 1, speedLogE: mu, gamma: 0.398_942_3 / sigma)
    }
}

enum FilmTestImages {
    static func jpeg(width: Int, height: Int) -> Data {
        let img = CIImage(color: CIColor(red: 0.5, green: 0.4, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        return CIContext().jpegRepresentation(of: img, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
    }

}

struct StockToneTests {
    /// A correctly exposed mid-grey should come out as a mid tone on every film,
    /// negative (scanned) or slide (projected). Uses the expected density of each layer.
    @Test func midGreyRendersAsMidToneOnEveryStock() {
        for stock in FilmStock.all {
            let p = DevelopmentParameters.defaults(for: stock, seed: 1)
            let u = ScanModel.uniforms(stock: stock, parameters: p)
            let models = stock.layerModels(p)
            func render(_ logE: Float) -> Float {
                var d = SIMD3<Float>(repeating: 0)
                for m in models { d[m.channel] = m.dMin + m.expectedDevelopedDensity(logE: logE) }
                if stock.isMono { d = SIMD3(repeating: d.x) }
                let lin = ScanModel.scan(density: d, uniforms: u)
                return simd_dot(lin, SIMD3(0.2126, 0.7152, 0.0722))
            }
            let mid = render(0), dark = render(-1.2), bright = render(0.9)
            #expect(mid > 0.10 && mid < 0.30, "\(stock.name): mid-grey renders at \(mid)")
            #expect(dark < mid && mid < bright, "\(stock.name): tone order \(dark) \(mid) \(bright)")
        }
    }

    /// Reversal film: more light → less dye (a positive), negative film the opposite.
    @Test func reversalFilmFormsAPositive() {
        let slide = FilmStock.meridian100R, neg = FilmStock.studio160N
        let ps = DevelopmentParameters.defaults(for: slide, seed: 3)
        let pn = DevelopmentParameters.defaults(for: neg, seed: 3)
        let ms = slide.layerModels(ps)[1], mn = neg.layerModels(pn)[1]
        #expect(ms.expectedDevelopedDensity(logE: -1) > ms.expectedDevelopedDensity(logE: 1))
        #expect(mn.expectedDevelopedDensity(logE: -1) < mn.expectedDevelopedDensity(logE: 1))
        // The stochastic field follows the same direction.
        func mean(_ m: LayerModel, _ logE: Float) -> Float {
            (0..<200).map { i in
                CrystalField.density(at: SIMD2(Float(i % 20) * 21.7, Float(i / 20) * 23.3), layer: m, pixelSigma: 5,
                                     logExposure: { _ in logE })
            }.reduce(0, +) / 200
        }
        #expect(mean(ms, -1) > mean(ms, 1) + 1)
    }

    /// Pushing steepens the curve and adds fog; pulling flattens it.
    @Test func pushRaisesContrastAndFog() {
        let layer = FilmStock.street400N.layers[1]
        let normal = LayerModel(layer: layer, grainScale: 1, seed: 1)
        let pushed = LayerModel(layer: layer, grainScale: 1, seed: 1, push: 2)
        let pulled = LayerModel(layer: layer, grainScale: 1, seed: 1, push: -1)
        #expect(pushed.meanThresholdSigma < normal.meanThresholdSigma)
        #expect(pulled.meanThresholdSigma > normal.meanThresholdSigma)
        #expect(pushed.dMin > normal.dMin)
        #expect(pushed.radiusMean > normal.radiusMean)
    }

    /// The fine grain controls change the grain, never the mean tone of the film.
    @Test func grainControlsKeepMeanDensity() {
        let layer = FilmStock.avenue400.layers[1]
        let base = LayerModel(layer: layer, grainScale: 1, seed: 1)
        let off = LayerModel(layer: layer, grainScale: 1, seed: 1, grainAmount: 0)
        let strong = LayerModel(layer: layer, grainScale: 1, seed: 1, grainAmount: 2)
        let soft = LayerModel(layer: layer, grainScale: 1, seed: 1, cloudSoftness: 1.5)
        let clumpy = LayerModel(layer: layer, grainScale: 1, seed: 1, sizeSpread: 1.6)
        #expect(off.fluctuation == 0)
        #expect(abs(strong.fluctuation - 2 * base.fluctuation) < 1e-6)
        #expect(soft.radiusMean > base.radiusMean && soft.amplitude < base.amplitude)
        #expect(clumpy.spread > base.spread)
        // Full development still gives the stock's density range.
        for m in [base, soft, clumpy] {
            let rho = Float(m.count) / (m.cell * m.cell)
            let full = rho * m.amplitude * 2 * .pi * m.radiusMean * m.radiusMean * exp(2 * m.spread * m.spread)
            #expect(abs(full - layer.curve.range) < 1e-3)
        }
    }

    /// Bleach bypass adds neutral silver density: lower saturation, same order of tones.
    @Test func bleachBypassDesaturates() {
        let stock = FilmStock.street400N
        var p = DevelopmentParameters.defaults(for: stock, seed: 1)
        let plain = ScanModel.uniforms(stock: stock, parameters: p)
        p.silverRetention = 1
        let bleached = ScanModel.uniforms(stock: stock, parameters: p)
        let d = SIMD3<Float>(0.9, 1.4, 1.1)  // a coloured patch
        func spread(_ v: SIMD3<Float>) -> Float { v.max() - v.min() }
        let a = ScanModel.scan(density: d, uniforms: plain), b = ScanModel.scan(density: d, uniforms: bleached)
        #expect(spread(b) / max(b.sum(), 1e-4) < spread(a) / max(a.sum(), 1e-4))
    }

    @Test func oldSavedParametersStillDecode() throws {
        let json = #"{"filmStockID":"ember640t","exposureEV":0.5,"scan":{"exposureEV":0,"contrast":1,"blackPoint":0,"whitePoint":1,"saturation":1,"whiteBalanceKelvin":3200},"halationScale":1,"grainScale":1,"seed":42}"#
        let p = try JSONDecoder().decode(DevelopmentParameters.self, from: Data(json.utf8))
        #expect(p.pushStops == 0 && p.silverRetention == 0 && p.scan.tint == 0 && p.seed == 42)
    }

    /// The light filter: 0 keeps the daylight decode, 1 maps the measured light onto the
    /// film's balance (shade → daylight film neutral, tungsten film under tungsten → daylight decode).
    @Test func lightFilterMapsMeasuredLightToFilmBalance() {
        let fixed = SourceLoader.decodeBalance(asShotKelvin: 7000, asShotTint: 5, adaptation: 0, filmKelvin: 5500)
        #expect(abs(fixed.kelvin - 5500) < 1 && fixed.tint == 0)
        let shade = SourceLoader.decodeBalance(asShotKelvin: 7000, asShotTint: 0, adaptation: 1, filmKelvin: 5500)
        #expect(abs(shade.kelvin - 7000) < 5)
        let tungstenFilm = SourceLoader.decodeBalance(asShotKelvin: 3200, asShotTint: 0, adaptation: 1, filmKelvin: 3200)
        #expect(abs(tungstenFilm.kelvin - 5500) < 5)
        let partial = SourceLoader.decodeBalance(asShotKelvin: 7000, asShotTint: 0, adaptation: 0.5, filmKelvin: 5500)
        #expect(partial.kelvin > 5500 && partial.kelvin < 7000)
    }

    /// Faster films carry fewer, larger crystals: more grain from the same simulation.
    @Test func fasterFilmsAreGrainier() {
        func noise(_ stock: FilmStock) -> Float {
            let p = DevelopmentParameters.defaults(for: stock, seed: 9)
            let m = stock.layerModels(p)[1]
            let v = (0..<300).map { i in
                CrystalField.density(at: SIMD2(Float(i % 20) * 19.1, Float(i / 20) * 17.3), layer: m, pixelSigma: 6,
                                     logExposure: { _ in 0 })
            }
            let mean = v.reduce(0, +) / Float(v.count)
            return sqrt(v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(v.count))
        }
        #expect(noise(.vivant50R) < noise(.studio160N))
        #expect(noise(.studio160N) < noise(.avenue400))
    }

    /// Frames shot with digital zoom in Bayer RAW are stored unzoomed; development crops the centre.
    @Test func cropZoomCropsTheCentre() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("crop-\(UUID().uuidString).png")
        let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        defer { try? FileManager.default.removeItem(at: url) }
        let full = try SourceLoader.linearImage(url: url, maxLongEdge: 4000)
        let cropped = try SourceLoader.linearImage(url: url, maxLongEdge: 4000, cropZoom: 2)
        #expect(full.extent.width == 400 && full.extent.height == 300)
        #expect(cropped.extent.width == 200 && cropped.extent.height == 150)
    }
}


/// The look editor develops from a small linear EXR proxy; it must match a direct develop.
struct PreviewProxyTests {
    @Test func proxyDevelopMatchesDirectDevelop() async throws {
        let jpg = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("web/filmphysics/neon.jpg")
        guard FileManager.default.fileExists(atPath: jpg.path), let dev = FilmDeveloper.shared else { return }
        let tmp = FileManager.default.temporaryDirectory
        let exr = tmp.appendingPathComponent(UUID().uuidString + ".tiff")
        let stock = FilmStock.avenue400
        var p = DevelopmentParameters.defaults(for: stock, seed: 7)
        p.lightAdaptation = 0.8
        try dev.makePreviewProxy(source: jpg, longEdge: 1800, lightAdaptation: p.lightAdaptation,
                                 filmKelvin: stock.colorTemperatureKelvin, to: exr)
        func mean(_ src: URL) async throws -> Float {
            let out = tmp.appendingPathComponent(UUID().uuidString + ".tiff")
            let control = DevelopControl(isFast: true, onProgress: { _, _ in }, onThermalTick: { _, _ in })
            _ = try await dev.develop(DevelopRequest(sourceURL: src, stock: stock, parameters: p, longEdge: 1800,
                                                     outputTIFF: out), control: control)
            let px = try dev.readPixels(url: out)
            return px.map { ($0.x + $0.y + $0.z) / 3 }.reduce(0, +) / Float(max(1, px.count))
        }
        let direct = try await mean(jpg)
        let proxy = try await mean(exr)
        #expect(direct > 0.02)
        #expect(abs(proxy - direct) < 0.25 * direct)
    }
}
