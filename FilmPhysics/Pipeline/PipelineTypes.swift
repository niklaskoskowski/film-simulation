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
    var fastShare: Float = 0
    var fastMu: Float = 0
    var fastSigma: Float = 1
    var fastMeanMu: Float = 0
    var fastMeanSigma: Float = 1

    init(_ m: LayerModel) {
        fastShare = m.fastShare
        fastMu = m.fastMu
        fastSigma = m.fastSigma
        fastMeanMu = m.fastMeanMu
        fastMeanSigma = m.fastMeanSigma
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
    /// Density of the film at the dark end of the stock's window (bleach-bypass base).
    var densityLow: SIMD3<Float>
    var densityHigh: SIMD3<Float>
    var densityShift: SIMD3<Float>
    var contrast: Float
    var blackPoint: Float
    var whitePoint: Float
    var saturation: Float
    var mono: UInt32
    var reversal: UInt32 = 0
    var viewRange: Float = 2.8
    /// Bleach bypass: retained silver density per unit of dye density.
    var silver: Float = 0
    /// Negative: printing exposure offset per channel (lab grey balance).
    /// Slide: density that projects as full white.
    var printOffset: SIMD3<Float> = .zero
    var paperDMin: Float = 0.08
    var paperRange: Float = 2.2
    var paperSigma: Float = 0.44
    var flare: Float = 0
    /// 1 = a smoothed density texture for the scanner's colour channels is bound.
    var chroma: UInt32 = 0
}

/// Colour print paper (RA-4 / B&W fibre-like): the positive is the paper's own
/// sigmoid response to light through the negative. This gives the soft highlight
/// roll-off into paper white and the deep but smooth blacks of a real print.
struct ScatterUniforms {
    var sigmaPx: SIMD3<Float>
    /// > 0: exponential kernel decay^|i| instead of the gaussians.
    var decay: SIMD3<Float> = .zero
    var step: SIMD2<Int32>
    var radius: Int32
}

struct InhibitUniforms {
    var mu: Float
    var sigma: Float
    var own: Float
    var cross: Float
}

/// Light scatter in the emulsion and development inhibitors (adjacency effects).
enum EmulsionOptics {
    /// Scatter grows with the depth the light has travelled. Kept below what real colour film
    /// shows (red record σ ≈ 4 µm) on purpose: the picture should stay crisp.
    /// Per-pixel decay of an exponential line spread of length λ, chosen so the sampled kernel
    /// has the film's exact MTF at 50 cycles/mm (or as high as the pixels resolve).
    static func scatterDecay(length: Float, umPerPx: Float) -> Float {
        let f = min(0.05, 0.35 / umPerPx)               // cycles per µm
        let x = 2 * Float.pi * length * f
        let m = 1 / (1 + x * x), c = cos(2 * .pi * f * umPerPx)
        let b = 1 - m * c, a = 1 - m
        return (b - sqrt(max(0, b * b - a * a))) / a
    }

    static func scatterSigma(depth: Float) -> Float { 0.8 + 0.1 * depth }
    /// How far the inhibitor diffuses in the wet emulsion (gaussian σ, µm).
    static let inhibitorSpread: Float = 15
    static let own: Float = 0.20
    static let cross: Float = 0.05
    /// Black-and-white film has a single record: only its own adjacency effect.
    static let ownMono: Float = 0.26
}

enum Paper {
    static let dMin: Float = 0.08
    static let range: Float = 2.2
    /// Contrast of the print. Lower than a glossy RA-4 paper (≈2.5) on purpose: a screen has no
    /// viewing flare to soften it, so a steep paper looks harsh and oversaturated.
    static let gamma: Float = 1.6
    /// Mid-grey on the print: 18 % reflectance relative to paper white.
    static let midGreyDensity: Float = -log10(0.18)
    /// Slides are projected a little darker than a print: rich mid-tones.
    static let slideMidGrey: Float = 0.16
    /// Light the lab scanner / enlarger spreads the colour channels over (µm on the film); lab scanners resolve colour far coarser than luminance.
    static let chromaSpreadMicrometers: Float = 30
    /// Luminance weights of the C, M, Y dye densities.
    static let lumaWeights = SIMD3<Float>(0.30, 0.50, 0.20)

    static func inverseCDF(_ p: Float) -> Float {
        var lo: Float = -8, hi: Float = 8
        for _ in 0..<60 {
            let mid = (lo + hi) / 2
            if FilmMath.normalCDF(mid) < p { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }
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
        // Mid-grey density as the crystal field actually develops it (size-weighted thresholds),
        // at normal processing: the lab balances on that; push/pull still changes the print.
        var normal = p
        normal.pushStops = 0
        var mid = SIMD3<Float>(repeating: 0)
        let models = stock.layerModels(normal)
        for m in models { mid[m.channel] = m.dMin + m.expectedDevelopedDensity(logE: 0) }
        if models.count == 1 { mid = SIMD3(repeating: mid[models[0].channel]) }
        // Reversal film gets *less* dense with more light, so every brightening shift flips sign.
        let gammas = SIMD3<Float>(layers.map { $0.curve.printGamma }) * (stock.isReversal ? -1 : 1)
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
        let contrast = max(0.3, p.scan.contrast)
        let paperSigma = Paper.range * 0.398_942_3 / (Paper.gamma * contrast)
        let offset: SIMD3<Float>
        if stock.isReversal {
            // Projector/scanner exposure set so mid-grey projects at `slideMidGrey`, per channel (grey balance).
            offset = mid - SIMD3(repeating: -log10(Paper.slideMidGrey))
        } else {
            // Printer exposure per channel so a mid-grey negative prints as neutral 18 % grey:
            // what a lab printer's grey balance does.
            let target = paperSigma * Paper.inverseCDF(Paper.midGreyDensity / Paper.range)
            offset = mid + SIMD3(repeating: target)
        }
        return ScanUniforms(
            maskDensity: mask,
            densityLow: low,
            densityHigh: high,
            densityShift: shift,
            contrast: contrast,
            blackPoint: p.scan.blackPoint,
            whitePoint: max(p.scan.whitePoint, p.scan.blackPoint + 0.05),
            saturation: mono ? 0 : p.scan.saturation,
            mono: mono ? 1 : 0,
            reversal: stock.isReversal ? 1 : 0,
            viewRange: max(0.5, (low - high).sum() / 3),
            silver: stock.isReversal ? 0 : 0.9 * max(0, min(1, p.silverRetention)),
            printOffset: offset,
            paperDMin: Paper.dMin,
            paperRange: Paper.range,
            paperSigma: paperSigma,
            flare: stock.isReversal ? 0.003 : 0
        )
    }

    /// CPU reference of the scan kernel for one pixel (tests; no chroma smoothing).
    static func scan(density D: SIMD3<Float>, uniforms u: ScanUniforms) -> SIMD3<Float> {
        let silverD = u.silver * simd_max(D - u.densityLow, .zero).sum() / 3
        let Dn = D + SIMD3(repeating: silverD)
        let Dm = Dn + u.densityShift
        var lin: SIMD3<Float>
        func p10(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(pow(10, v.x), pow(10, v.y), pow(10, v.z)) }
        if u.reversal != 0 {
            lin = p10(-(Dm - u.printOffset))
            let m = Paper.slideMidGrey
            lin = SIMD3(m * pow(lin.x / m, u.contrast), m * pow(lin.y / m, u.contrast), m * pow(lin.z / m, u.contrast))
            lin = (lin + SIMD3(repeating: u.flare)) / (1 + u.flare)
        } else {
            let logEp = u.printOffset - Dm
            let Dp = SIMD3<Float>(repeating: u.paperDMin) + u.paperRange *
                SIMD3(FilmMath.normalCDF(logEp.x / u.paperSigma), FilmMath.normalCDF(logEp.y / u.paperSigma),
                      FilmMath.normalCDF(logEp.z / u.paperSigma))
            lin = p10(-(Dp - SIMD3(repeating: u.paperDMin)))
        }
        lin = finish(lin, u)
        if u.mono != 0 { lin = SIMD3(repeating: lin.x) }
        let lum = simd_dot(lin, SIMD3(0.2126, 0.7152, 0.0722))
        return simd_max(lum + (lin - lum) * u.saturation, SIMD3(repeating: 0))
    }

    /// Shadows/highlights adjustment and a soft shoulder instead of a hard clip.
    static func finish(_ v: SIMD3<Float>, _ u: ScanUniforms) -> SIMD3<Float> {
        let b = u.blackPoint * 0.25
        var x = (v - SIMD3(repeating: b)) / max(u.whitePoint - b, 1e-3)
        func shoulder(_ t: Float) -> Float { t < 0.85 ? max(t, 0) : 0.85 + 0.15 * (1 - exp(-(t - 0.85) / 0.15)) }
        x = SIMD3(shoulder(x.x), shoulder(x.y), shoulder(x.z))
        return x
    }
}
