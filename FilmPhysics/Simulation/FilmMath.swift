import Foundation
import simd

/// Pure math shared by the Metal pipeline (mirrored in Shaders.metal),
/// the Grain Microscope and the tests.
///
/// APPROXIMATIONS (documented on purpose):
/// - No spectra: three channels + a per-stock 3×3 sensitivity matrix.
/// - Crystals live on a stratified grid (n per cell) instead of a true Poisson/
///   blue-noise distribution; this is a cheap blue-noise-like layout.
/// - A crystal develops if the local log exposure exceeds its personal threshold.
///   Thresholds are gaussian in log E, so the *expected* density follows the
///   characteristic curve Dmin + range·Φ((logE − speed)/σ). The H&D curve is
///   therefore an emergent property of the stochastic field, not a LUT.
/// - Each developed crystal becomes one gaussian dye cloud; optical densities add
///   (Beer–Lambert). Pixel integration is approximated by convolving every cloud
///   with a gaussian pixel footprint.
/// - Light scatter in the emulsion is one gaussian per layer, wider with depth and weaker
///   than in real film. Development inhibitors shift the local log exposure by the difference
///   between a crystal's own activity and the diffused activity around it (all layers).
/// - Halation is a sum of three gaussians applied to the over-threshold exposure,
///   added back *before* development so it creates real density and grain.
enum FilmMath {
    // MARK: Statistics

    static func normalCDF(_ x: Float) -> Float {
        0.5 * (1 + erf(x / sqrt(2)))
    }

    /// Expected developed fraction for a layer at a given log10 exposure.
    // Push/pull processing (per stop of push). A one-stop push recovers about
    // 0.22 of the 0.30 log10 units the film was underexposed by: shadows are lost.
    static let pushSpeedGain: Float = 0.22
    static let pushContrastGain: Float = 0.16
    static let pushFog: Float = 0.035

    static func developProbability(logE: Float, curve: CharacteristicCurve) -> Float {
        curve.developed(logE)
    }

    static func expectedDensity(logE: Float, curve: CharacteristicCurve) -> Float {
        curve.dMin + curve.range * developProbability(logE: logE, curve: curve)
    }

    // MARK: Colour temperature

    /// Approximate linear RGB of a black body at `kelvin`, normalised to G = 1.
    /// (Tanner Helland fit, linearised with sRGB → linear.)
    static func blackBodyLinearRGB(kelvin: Float) -> SIMD3<Float> {
        let t = max(1000, min(40000, kelvin)) / 100
        var r: Float, g: Float, b: Float
        if t <= 66 {
            r = 255
            g = 99.4708025861 * log(t) - 161.1195681661
        } else {
            r = 329.698727446 * pow(t - 60, -0.1332047592)
            g = 288.1221695283 * pow(t - 60, -0.0755148492)
        }
        if t >= 66 {
            b = 255
        } else if t <= 19 {
            b = 0
        } else {
            b = 138.5177312231 * log(t - 10) - 305.0447927307
        }
        func lin(_ v: Float) -> Float {
            let c = max(0, min(255, v)) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let rgb = SIMD3<Float>(lin(r), lin(g), max(lin(b), 0.001))
        return rgb / max(rgb.y, 0.0001)
    }

    /// Gains that neutralise light of `illuminantKelvin` for a film balanced at `stockKelvin`.
    /// Applied at scan time (like colour filtration in printing).
    static func whiteBalanceGains(stockKelvin: Float, targetKelvin: Float) -> SIMD3<Float> {
        let stock = blackBodyLinearRGB(kelvin: stockKelvin)
        let target = blackBodyLinearRGB(kelvin: targetKelvin)
        return stock / target
    }

    /// Balance a daylight-referred scene for a film balanced at `stockKelvin`:
    /// tungsten film is more sensitive to blue so tungsten light renders neutral.
    static func stockBalanceGains(stockKelvin: Float) -> SIMD3<Float> {
        let g = blackBodyLinearRGB(kelvin: 5500) / blackBodyLinearRGB(kelvin: stockKelvin)
        return g / g.y
    }

    // MARK: Halation PSF

    /// Radially symmetric PSF (2D density per µm²). Integrates to 1 over the plane.
    static func halationPSF(radius r: Float, parameters h: HalationParameters) -> Float {
        let w = h.radiusWeights / max(h.radiusWeights.sum(), 1e-6)
        var v: Float = 0
        for i in 0..<3 {
            let s = h.radiiMicrometers[i]
            v += w[i] * exp(-(r * r) / (2 * s * s)) / (2 * .pi * s * s)
        }
        return v
    }

    // MARK: Deterministic hashing (identical in Metal)

    @inline(__always)
    static func pcg(_ v: UInt32) -> UInt32 {
        let state = v &* 747_796_405 &+ 2_891_336_453
        let word = ((state >> ((state >> 28) &+ 4)) ^ state) &* 277_803_737
        return (word >> 22) ^ word
    }

    @inline(__always)
    static func unit(_ h: UInt32) -> Float {
        Float(h >> 8) * (1.0 / 16_777_216.0)
    }

    @inline(__always)
    static func gaussian(_ u1: Float, _ u2: Float) -> Float {
        sqrt(-2 * log(max(u1, 1e-7))) * cos(2 * .pi * u2)
    }

    static func layerSeed(seed: UInt32, channel: Int) -> UInt32 {
        pcg(seed ^ pcg(UInt32(channel) &+ 0x9E37_79B9))
    }

    static func cellHash(cx: Int32, cy: Int32, layerSeed: UInt32) -> UInt32 {
        pcg(UInt32(bitPattern: cx) &+ pcg(UInt32(bitPattern: cy) &+ layerSeed))
    }
}

/// Per-layer parameters after applying the emulsion grain scale. Mirrors `LayerGPU` in Metal.
struct LayerModel: Sendable {
    var channel: Int
    var cell: Float
    var radiusMean: Float
    var spread: Float
    var mu: Float
    var sigma: Float
    var sizeShift: Float
    var amplitude: Float
    var dMin: Float
    var count: Int
    var layerSeed: UInt32
    var depth: Float
    var thickness: Float
    /// Scale of the stochastic part of the density (1/√sheets).
    var fluctuation: Float
    var range: Float
    /// Reversal (slide) process: dye forms where the first developer did *not* develop.
    var reversal: Bool
    /// Fast crystal population (0 = none), see `FastCrystals`.
    var fastShare: Float = 0
    var fastMu: Float = 0
    var fastSigma: Float = 1

    /// - Parameters:
    ///   - push: development push (+) / pull (−) in stops. Longer development lets
    ///     crystals with weaker latent images develop (speed ↑), steepens the curve,
    ///     adds chemical fog and grows the dye clouds.
    ///   - grainAmount: scales the stochastic part of the density (coating thickness: fewer
    ///     independent crystal sheets → more visible grain). 0 = the exact mean density, grainless.
    ///   - cloudSoftness: dye-cloud size relative to the crystal spacing (soft, overlapping
    ///     clouds vs. crisp, separate dots). Mean density is kept.
    ///   - sizeSpread: width of the crystal size distribution (uniform vs. clumpy grain).
    init(layer: EmulsionLayer, grainScale: Float, seed: UInt32, push: Float = 0, reversal: Bool = false,
         grainAmount: Float = 1, cloudSoftness: Float = 1, sizeSpread: Float = 1) {
        let g = max(0.4, min(3, grainScale))
        let soft = max(0.4, min(2.5, cloudSoftness))
        let pp = max(-2, min(3, push))
        let cloudGrowth = 1 + 0.05 * pp
        self.reversal = reversal
        channel = layer.channel.rawValue
        cell = layer.cellMicrometers * g
        radiusMean = layer.cloudRadiusMicrometers * g * cloudGrowth * soft
        spread = layer.radiusSpread * max(0.2, min(2.5, sizeSpread))
        mu = layer.curve.speedLogE - FilmMath.pushSpeedGain * pp
        sigma = layer.curve.thresholdSigma / max(0.5, 1 + FilmMath.pushContrastGain * pp)
        sizeShift = layer.sizeSensitivity
        if let f = layer.curve.fast {
            // A measured curve already contains the size effect (bigger crystals are faster):
            // take it out of the thresholds so the crystal field reproduces the measurement.
            let s = layer.radiusSpread, st = 2 * layer.sizeSensitivity * s / log(10)
            let shift = 2 * s * st, steep = max(0.5, 1 + FilmMath.pushContrastGain * pp)
            func own(_ v: Float) -> Float { sqrt(max(0.01, v * v - st * st)) / steep }
            mu += shift
            sigma = own(layer.curve.thresholdSigma)
            fastShare = f.share
            fastMu = f.speedLogE - FilmMath.pushSpeedGain * pp + shift
            fastSigma = own(f.sigma)
        }
        dMin = layer.curve.dMin + FilmMath.pushFog * max(0, pp)
        count = max(1, min(4, layer.crystalsPerCell))
        layerSeed = FilmMath.layerSeed(seed: seed, channel: layer.channel.rawValue)
        depth = layer.depthMicrometers
        thickness = layer.thicknessMicrometers
        fluctuation = max(0, min(4, grainAmount)) / sqrt(max(1, layer.grainSheets))
        range = layer.curve.range
        // Full development must give `range` on average:
        // ρ · A · 2π · E[r²] = range, E[r²] = r̄² · exp(2 s²) for log-normal sizes.
        let rho = Float(count) / (cell * cell)
        let meanR2 = radiusMean * radiusMean * exp(2 * spread * spread)
        amplitude = layer.curve.range / (rho * 2 * .pi * meanR2)
    }

    /// Expected density above base of an infinite sheet at uniform exposure.
    /// Each crystal contributes ∝ r², so its threshold is averaged with r² weights:
    /// with g ~ N(0,1), r² e^{…} reweights g to N(2s, 1) and the size-dependent
    /// threshold shift becomes gaussian with mean μT and spread σT.
    var meanThresholdMu: Float { mu - meanSizeShift }
    var meanThresholdSigma: Float { withSizeSpread(sigma) }
    var fastMeanMu: Float { fastMu - meanSizeShift }
    var fastMeanSigma: Float { withSizeSpread(fastSigma) }
    private var meanSizeShift: Float { 2 * sizeShift * spread * 2 * spread / log(10) }
    private func withSizeSpread(_ s: Float) -> Float {
        let st = 2 * sizeShift * spread / log(10)
        return sqrt(s * s + st * st)
    }
    /// Centre and width of all thresholds together (both populations).
    var overallMu: Float { (1 - fastShare) * meanThresholdMu + fastShare * fastMeanMu }
    var overallSigma: Float {
        let a = meanThresholdSigma, b = fastMeanSigma, d = meanThresholdMu - fastMeanMu
        return sqrt((1 - fastShare) * a * a + fastShare * b * b + fastShare * (1 - fastShare) * d * d)
    }
    func expectedDevelopedDensity(logE: Float) -> Float {
        var p = FilmMath.normalCDF((logE - meanThresholdMu) / meanThresholdSigma)
        if fastShare > 0 { p += fastShare * (FilmMath.normalCDF((logE - fastMeanMu) / fastMeanSigma) - p) }
        return range * (reversal ? 1 - p : p)
    }

    /// Does this crystal carry dye after processing?
    func formsDye(logE: Float, threshold: Float) -> Bool {
        (logE >= threshold) != reversal
    }

    /// Largest radius we consider when gathering neighbours (≈ +2σ of the size distribution).
    var maxRadius: Float { radiusMean * exp(2 * spread) }
}

struct Crystal: Sendable {
    var position: SIMD2<Float>   // µm on the film plane
    var radius: Float            // dye cloud gaussian sigma, µm
    var thresholdLogE: Float
    var depth: Float             // 0…1 inside the layer
    var channel: Int
}

enum CrystalField {
    /// Crystals of one grid cell. Must stay in sync with `crystalAt` in Shaders.metal.
    static func crystals(cx: Int32, cy: Int32, layer: LayerModel) -> [Crystal] {
        var out: [Crystal] = []
        out.reserveCapacity(layer.count)
        let base = FilmMath.cellHash(cx: cx, cy: cy, layerSeed: layer.layerSeed)
        for k in 0..<layer.count {
            out.append(crystal(base: base, k: k, cx: cx, cy: cy, layer: layer))
        }
        return out
    }

    @inline(__always)
    static func crystal(base: UInt32, k: Int, cx: Int32, cy: Int32, layer: LayerModel) -> Crystal {
        var h = FilmMath.pcg(base &+ UInt32(k) &* 0x68E3_1DA4)
        let u1 = FilmMath.unit(h); h = FilmMath.pcg(h)
        let u2 = FilmMath.unit(h); h = FilmMath.pcg(h)
        let u3 = FilmMath.unit(h); h = FilmMath.pcg(h)
        let u4 = FilmMath.unit(h); h = FilmMath.pcg(h)
        let u5 = FilmMath.unit(h); h = FilmMath.pcg(h)
        let u6 = FilmMath.unit(h); h = FilmMath.pcg(h)
        let u7 = FilmMath.unit(h)
        // Stratify inside the cell: crystal k occupies its own sub-strip.
        let n = Float(layer.count)
        let fx = (Float(k) + u1) / n
        let pos = SIMD2<Float>((Float(cx) + fx) * layer.cell, (Float(cy) + u2) * layer.cell)
        let g1 = max(-2.5, min(2.5, FilmMath.gaussian(u3, u4)))
        let sizeFactor = exp(layer.spread * g1)
        let g2 = FilmMath.gaussian(u5, u6)
        // The fast crystals are coated on top of the slow ones.
        let fast = u7 < layer.fastShare
        let threshold = (fast ? layer.fastMu : layer.mu) + (fast ? layer.fastSigma : layer.sigma) * g2 - layer.sizeShift * log10(sizeFactor) * 2
        return Crystal(position: pos, radius: layer.radiusMean * sizeFactor,
                       thresholdLogE: threshold, depth: u7, channel: layer.channel)
    }

    /// Optical density of one layer at `p` (µm) given an exposure lookup in log10 units.
    /// CPU reference of the Metal develop kernel (used by tests and the microscope).
    static func density(at p: SIMD2<Float>, layer: LayerModel, pixelSigma: Float,
                        logExposure: (SIMD2<Float>) -> Float) -> Float {
        let reach = 3 * sqrt(layer.maxRadius * layer.maxRadius + pixelSigma * pixelSigma)
        let x0 = Int32(floor((p.x - reach) / layer.cell)), x1 = Int32(floor((p.x + reach) / layer.cell))
        let y0 = Int32(floor((p.y - reach) / layer.cell)), y1 = Int32(floor((p.y + reach) / layer.cell))
        var d: Float = 0
        for cy in y0...y1 {
            for cx in x0...x1 {
                for c in crystals(cx: cx, cy: cy, layer: layer) {
                    guard layer.formsDye(logE: logExposure(c.position), threshold: c.thresholdLogE) else { continue }
                    let s2 = c.radius * c.radius + pixelSigma * pixelSigma
                    let dist2 = simd_length_squared(p - c.position)
                    d += layer.amplitude * (c.radius * c.radius / s2) * exp(-dist2 / (2 * s2))
                }
            }
        }
        let mean = layer.expectedDevelopedDensity(logE: logExposure(p))
        return layer.dMin + mean + layer.fluctuation * (d - mean)
    }
}
