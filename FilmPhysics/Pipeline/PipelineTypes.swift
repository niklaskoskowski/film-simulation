import Foundation
import simd

// Uniform structs – memory layout must match Shaders.metal.

struct ExposeUniforms {
    var matrix: simd_float3x3
    var gains: SIMD3<Float>
    var exposureScale: Float
    var mono: UInt32
}

struct HalationUniforms {
    var layerWeights: simd_float3x3
    var radiusWeights: SIMD3<Float>
    var threshold: Float
    var strength: Float
    var factor: UInt32
}

struct LayerGPU {
    var cell: Float
    var radiusMean: Float
    var spread: Float
    var mu: Float
    var sigma: Float
    var sizeShift: Float
    var amplitude: Float
    var dMin: Float
    var maxRadius: Float
    var count: UInt32
    var layerSeed: UInt32
    var channel: UInt32
    var fluctuation: Float = 1
    var range: Float = 0
    var meanMu: Float = 0
    var meanSigma: Float = 1
    var reversal: UInt32 = 0

    init(_ m: LayerModel) {
        cell = m.cell
        radiusMean = m.radiusMean
        spread = m.spread
        mu = m.mu
        sigma = m.sigma
        sizeShift = m.sizeShift
        amplitude = m.amplitude
        dMin = m.dMin
        maxRadius = m.maxRadius
        count = UInt32(m.count)
        layerSeed = m.layerSeed
        channel = UInt32(m.channel)
        fluctuation = m.fluctuation
        range = m.range
        meanMu = m.meanThresholdMu
        meanSigma = m.meanThresholdSigma
        reversal = m.reversal ? 1 : 0
    }

    static let empty = LayerGPU(cell: 1, radiusMean: 1, spread: 0, mu: 0, sigma: 1, sizeShift: 0,
                                amplitude: 0, dMin: 0, maxRadius: 1, count: 0, layerSeed: 0, channel: 0)

    init(cell: Float, radiusMean: Float, spread: Float, mu: Float, sigma: Float, sizeShift: Float,
         amplitude: Float, dMin: Float, maxRadius: Float, count: UInt32, layerSeed: UInt32, channel: UInt32) {
        self.cell = cell; self.radiusMean = radiusMean; self.spread = spread; self.mu = mu
        self.sigma = sigma; self.sizeShift = sizeShift; self.amplitude = amplitude; self.dMin = dMin
        self.maxRadius = maxRadius; self.count = count; self.layerSeed = layerSeed; self.channel = channel
    }
}

struct DevelopUniforms {
    var umPerPixel: Float
    var pixelSigma: Float
    var origin: SIMD2<UInt32>
    var imageSize: SIMD2<UInt32>
    var layerCount: UInt32
    var mono: UInt32
    var layers: (LayerGPU, LayerGPU, LayerGPU)
}

struct ScanUniforms {
    var maskDensity: SIMD3<Float>
    var densityLow: SIMD3<Float>
    var densityHigh: SIMD3<Float>
    var densityShift: SIMD3<Float>
    var contrast: Float
    var blackPoint: Float
    var whitePoint: Float
    var saturation: Float
    var mono: UInt32
    var reversal: UInt32 = 0
    /// Reversal: density range of the scan window, viewed as transmitted light.
    var viewRange: Float = 2.8
    /// Bleach bypass: retained silver density per unit of dye density.
    var silver: Float = 0
}

/// Assumed film format: 36 × 24 mm, long edge = 36 mm.
enum FilmFormat {
    static let longEdgeMicrometers: Float = 36_000
    static let shortEdgeMicrometers: Float = 24_000

    static func micrometersPerPixel(longEdgePixels: Int) -> Float {
        longEdgeMicrometers / Float(max(1, longEdgePixels))
    }
}

/// Scan settings derived from stock + parameters (CPU side, also used in tests).
enum ScanModel {
    static func uniforms(stock: FilmStock, parameters p: DevelopmentParameters) -> ScanUniforms {
        let mono = stock.isMono
        let layers = LayerChannel.allCases.map { stock.layer($0) }
        let low = SIMD3<Float>(layers.map { stock.expectedDensity($0, logE: stock.scanWindowLogE.x) })
        let high = SIMD3<Float>(layers.map { stock.expectedDensity($0, logE: stock.scanWindowLogE.y) })
        // Reversal film gets *less* dense with more light, so every brightening shift flips sign.
        let gammas = SIMD3<Float>(layers.map { $0.curve.gamma }) * (stock.isReversal ? -1 : 1)
        var gains = mono ? SIMD3<Float>(repeating: 1)
            : FilmMath.whiteBalanceGains(stockKelvin: stock.colorTemperatureKelvin,
                                         targetKelvin: p.scan.whiteBalanceKelvin)
        if !mono { gains.y *= pow(2, -0.5 * max(-1, min(1, p.scan.tint))) }
        // More density = brighter positive, so a gain g shifts density by γ·log10(g).
        var shift = SIMD3<Float>(
            gammas.x * log10(max(gains.x, 1e-4)),
            gammas.y * log10(max(gains.y, 1e-4)),
            gammas.z * log10(max(gains.z, 1e-4))
        )
        shift += gammas * (p.scan.exposureEV * log10(2))
        let mask = -SIMD3<Float>(log10(stock.negativeMaskRGB.x), log10(stock.negativeMaskRGB.y), log10(stock.negativeMaskRGB.z))
        return ScanUniforms(
            maskDensity: mask,
            densityLow: low,
            densityHigh: high,
            densityShift: shift,
            contrast: max(0.3, p.scan.contrast),
            blackPoint: p.scan.blackPoint,
            whitePoint: max(p.scan.whitePoint, p.scan.blackPoint + 0.05),
            saturation: mono ? 0 : p.scan.saturation,
            mono: mono ? 1 : 0,
            reversal: stock.isReversal ? 1 : 0,
            viewRange: max(0.5, (low - high).sum() / 3),
            silver: stock.isReversal ? 0 : 0.9 * max(0, min(1, p.silverRetention))
        )
    }

    /// CPU reference of the scan kernel for one pixel (tests).
    static func scan(density D: SIMD3<Float>, uniforms u: ScanUniforms) -> SIMD3<Float> {
        let silverD = u.silver * simd_max(D - u.densityLow, .zero).sum() / 3
        let Dn = D + SIMD3(repeating: silverD)
        let T = SIMD3<Float>(pow(10, -(Dn.x + u.maskDensity.x)), pow(10, -(Dn.y + u.maskDensity.y)), pow(10, -(Dn.z + u.maskDensity.z)))
        let Dm = SIMD3<Float>(-log10(T.x), -log10(T.y), -log10(T.z)) - u.maskDensity + u.densityShift
        var den = u.densityHigh - u.densityLow
        den = SIMD3(den.x < 0 ? min(den.x, -1e-3) : max(den.x, 1e-3),
                    den.y < 0 ? min(den.y, -1e-3) : max(den.y, 1e-3),
                    den.z < 0 ? min(den.z, -1e-3) : max(den.z, 1e-3))
        var t = (Dm - u.densityLow) / den
        t = (t - u.blackPoint) / max(u.whitePoint - u.blackPoint, 1e-3)
        t = simd_clamp(t, SIMD3(repeating: 0), SIMD3(repeating: 1))
        func curve(_ x: Float) -> Float {
            let a = pow(x, u.contrast), b = pow(1 - x, u.contrast)
            return a / max(a + b, 1e-6)
        }
        let c = SIMD3<Float>(curve(t.x), curve(t.y), curve(t.z))
        var lin: SIMD3<Float>
        if u.reversal != 0 {
            // A slide is looked at, not printed: light through the film is the image.
            lin = SIMD3<Float>(pow(10, (c.x - 1) * u.viewRange), pow(10, (c.y - 1) * u.viewRange), pow(10, (c.z - 1) * u.viewRange))
        } else {
            lin = SIMD3<Float>(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2))
        }
        if u.mono != 0 { lin = SIMD3(repeating: lin.x) }
        let lum = simd_dot(lin, SIMD3(0.2126, 0.7152, 0.0722))
        return simd_max(lum + (lin - lum) * u.saturation, SIMD3(repeating: 0))
    }
}
