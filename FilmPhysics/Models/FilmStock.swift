import Foundation
import simd

/// Row-major 3×3 matrix that is easy to read in data definitions.
struct Matrix3x3: Codable, Hashable, Sendable {
    var r0: SIMD3<Float>
    var r1: SIMD3<Float>
    var r2: SIMD3<Float>

    init(_ r0: SIMD3<Float>, _ r1: SIMD3<Float>, _ r2: SIMD3<Float>) {
        self.r0 = r0; self.r1 = r1; self.r2 = r2
    }

    static let identity = Matrix3x3([1, 0, 0], [0, 1, 0], [0, 0, 1])

    func apply(_ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(simd_dot(r0, v), simd_dot(r1, v), simd_dot(r2, v))
    }

    /// Column-major simd matrix as Metal expects it.
    var simd: simd_float3x3 {
        simd_float3x3(rows: [r0, r1, r2])
    }
}

enum FilmType: String, Codable, Sendable {
    case color
    case blackAndWhite
}

/// Chemical process the film is made for.
enum FilmProcess: String, Codable, Sendable {
    /// C-41 style: developed silver forms dye → negative, scanned and inverted.
    case negative
    /// E-6 style: first developer develops the exposed crystals to silver only, the
    /// remaining crystals are fogged and form dye → a positive transparency.
    case reversal
}

/// Which colour record a layer belongs to. Index doubles as texture channel.
enum LayerChannel: Int, Codable, Sendable, CaseIterable {
    case red = 0      // red-sensitive, forms cyan dye
    case green = 1    // green-sensitive, forms magenta dye
    case blue = 2     // blue-sensitive, forms yellow dye

    var label: String {
        switch self {
        case .red: "Red"
        case .green: "Green"
        case .blue: "Blue"
        }
    }
}

/// H&D curve of one layer. The curve is *not* applied as a lookup table:
/// it parameterises the distribution of crystal thresholds, so the expected
/// density of the stochastic simulation follows this sigmoid (see FilmMath).
struct CharacteristicCurve: Codable, Hashable, Sendable {
    /// Base + fog density.
    var dMin: Float
    /// Maximum density reached when every crystal developed.
    var dMax: Float
    /// log10 exposure (relative to scene mid-grey) at which half the crystals develop.
    var speedLogE: Float
    /// Slope dD/dlogE in the straight-line part.
    var gamma: Float

    var range: Float { dMax - dMin }

    /// Standard deviation (log10 units) of crystal thresholds that produces `gamma`.
    /// Slope of range·Φ((x-μ)/σ) at μ is range·φ(0)/σ.
    var thresholdSigma: Float { range * 0.398_942_3 / gamma }

    /// Second, faster crystal population. Colour films coat each record as two or three
    /// sublayers of different speed; a measured curve needs at least two to be matched.
    /// With it, speed and gamma above describe the slow crystals.
    var fast: FastCrystals?

    /// Share of the density developed at a log exposure.
    func developed(_ logE: Float) -> Float {
        let slow = FilmMath.normalCDF((logE - speedLogE) / thresholdSigma)
        guard let f = fast else { return slow }
        return (1 - f.share) * slow + f.share * FilmMath.normalCDF((logE - f.speedLogE) / f.sigma)
    }

    /// Slope dD/dlogE around mid-grey, what a printing filter acts on.
    var printGamma: Float {
        fast == nil ? gamma : range * (developed(0.15) - developed(-0.15)) / 0.3
    }
}

struct FastCrystals: Codable, Hashable, Sendable {
    /// Fraction of the full density they carry.
    var share: Float
    var speedLogE: Float
    var sigma: Float
}

/// Measured sharpness of a stock, replacing the generic values in `EmulsionOptics`.
struct MeasuredOptics: Codable, Hashable, Sendable {
    /// Scatter as an exponential line spread exp(−|x|/λ), λ in µm for the red, green and
    /// blue record: MTF 1/(1 + (2πλf)²).
    var scatterLength: SIMD3<Float>
    var inhibitorSpread: Float
    var own: Float
    var cross: Float
}

struct EmulsionLayer: Codable, Hashable, Sendable {
    var channel: LayerChannel
    /// Depth of the layer centre below the emulsion surface (µm), and thickness.
    var depthMicrometers: Float
    var thicknessMicrometers: Float
    /// Crystal grid: each cell of this size holds `crystalsPerCell` stratified crystals.
    var cellMicrometers: Float
    var crystalsPerCell: Int
    /// Mean dye-cloud radius (gaussian sigma, µm) and log-normal spread of sizes.
    var cloudRadiusMicrometers: Float
    var radiusSpread: Float
    /// How strongly bigger crystals are more sensitive (log10 E shift per log10 size).
    var sizeSensitivity: Float
    var curve: CharacteristicCurve
    /// Colour of this record in the positive (used by the microscope legend).
    var dyeDisplayRGB: SIMD3<Float>
    /// A real layer is many crystals thick. The simulation renders one sheet of
    /// crystals; `grainSheets` independent sheets average together, so the
    /// density fluctuation shrinks by 1/√grainSheets while the mean is unchanged.
    /// Calibrated so the visual RMS granularity matches published film data (see
    /// PhysicsCalibrationTests).
    var grainSheets: Float = 26
}

struct HalationParameters: Codable, Hashable, Sendable {
    /// Exposure (relative to mid-grey = 1) above which light reaches the base strongly.
    var threshold: Float
    /// 0 = no anti-halation backing (remjet removed), 1 = perfect backing.
    var remjetFactor: Float
    /// Fraction of transmitted light reflected back by the base/pressure plate.
    var backReflection: Float
    /// Multi-scale PSF: radii (µm, gaussian sigma) and weights (normalised internally).
    var radiiMicrometers: SIMD3<Float>
    var radiusWeights: SIMD3<Float>
    /// Rows = layer receiving the back-exposure (R,G,B layer), columns = source channel.
    /// Long wavelengths reach the base and reflect more in normal film.
    var layerWeights: Matrix3x3

    var strength: Float { backReflection * (1 - remjetFactor) }
}

struct ScanParameters: Codable, Hashable, Sendable {
    var exposureEV: Float = 0
    var contrast: Float = 1
    var blackPoint: Float = 0
    var whitePoint: Float = 1
    var saturation: Float = 1
    var whiteBalanceKelvin: Float = 5500
    /// Green (−) … magenta (+) colour filtration at the scanner, −1…1 (≈ ±0.5 stop on green).
    var tint: Float = 0

    init(exposureEV: Float = 0, contrast: Float = 1, blackPoint: Float = 0, whitePoint: Float = 1,
         saturation: Float = 1, whiteBalanceKelvin: Float = 5500, tint: Float = 0) {
        self.exposureEV = exposureEV; self.contrast = contrast; self.blackPoint = blackPoint
        self.whitePoint = whitePoint; self.saturation = saturation
        self.whiteBalanceKelvin = whiteBalanceKelvin; self.tint = tint
    }

    // Older saved frames lack newer keys: decode every field leniently.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ScanParameters()
        exposureEV = try c.decodeIfPresent(Float.self, forKey: .exposureEV) ?? d.exposureEV
        contrast = try c.decodeIfPresent(Float.self, forKey: .contrast) ?? d.contrast
        blackPoint = try c.decodeIfPresent(Float.self, forKey: .blackPoint) ?? d.blackPoint
        whitePoint = try c.decodeIfPresent(Float.self, forKey: .whitePoint) ?? d.whitePoint
        saturation = try c.decodeIfPresent(Float.self, forKey: .saturation) ?? d.saturation
        whiteBalanceKelvin = try c.decodeIfPresent(Float.self, forKey: .whiteBalanceKelvin) ?? d.whiteBalanceKelvin
        tint = try c.decodeIfPresent(Float.self, forKey: .tint) ?? d.tint
    }
}

struct FilmStock: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let iso: Int
    let type: FilmType
    let summary: String
    let colorTemperatureKelvin: Float
    /// Scene linear RGB → exposure per layer (R,G,B layer).
    let sensitivityMatrix: Matrix3x3
    let layers: [EmulsionLayer]
    let halation: HalationParameters
    /// Transmission of the unexposed base incl. orange mask.
    let negativeMaskRGB: SIMD3<Float>
    /// log10 exposure window the scanner maps to black…white.
    let scanWindowLogE: SIMD2<Float>
    let scanDefaults: ScanParameters
    let accentRGB: SIMD3<Float>
    var process: FilmProcess = .negative
    /// Short descriptor for the film dial, e.g. "Slide · Daylight".
    var family: String = ""
    /// Set for stocks rebuilt from a data sheet.
    var optics: MeasuredOptics?

    var isReversal: Bool { process == .reversal }
    var isMono: Bool { type == .blackAndWhite }

    /// The stock's layers at another film speed: per stop faster the crystal grid and the
    /// dye clouds grow (≈12 % / 14 %), the size distribution widens and fewer independent
    /// crystal sheets fit the layer (×0.8). Curves and colour stay those of the stock.
    func layersAtSpeed(_ iso: Float?) -> [EmulsionLayer] {
        guard let iso, iso > 0, abs(iso - Float(self.iso)) > 0.5 else { return layers }
        let stops = log2(iso / Float(self.iso))
        return layers.map { l in
            var l = l
            l.cellMicrometers *= pow(1.12, stops)
            l.cloudRadiusMicrometers *= pow(1.14, stops)
            l.radiusSpread = max(0.1, l.radiusSpread + 0.02 * stops)
            l.grainSheets = max(2, l.grainSheets * pow(0.8, stops))
            return l
        }
    }

    func layerModels(_ p: DevelopmentParameters) -> [LayerModel] {
        layersAtSpeed(p.filmISO).prefix(3).map {
            LayerModel(layer: $0, grainScale: p.grainScale, seed: p.seed, push: p.pushStops, reversal: isReversal,
                       grainAmount: p.grainAmount, cloudSoftness: p.cloudSoftness, sizeSpread: p.sizeSpread)
        }
    }

    /// Expected density of a layer at a log exposure, for this stock's process (no push).
    func expectedDensity(_ layer: EmulsionLayer, logE: Float) -> Float {
        let p = FilmMath.developProbability(logE: logE, curve: layer.curve)
        return layer.curve.dMin + layer.curve.range * (isReversal ? 1 - p : p)
    }

    func layer(_ channel: LayerChannel) -> EmulsionLayer {
        layers.first { $0.channel == channel } ?? layers[0]
    }

    /// Representative curve (green record, or the single B&W layer).
    var characteristicCurve: CharacteristicCurve { layer(.green).curve }
}

// MARK: - Built-in stocks (own names and parameters); the full list is in FilmCatalog.swift

extension FilmStock {
    /// Tungsten balanced, no anti-halation backing → strong orange-red halation.
    static let ember640T: FilmStock = {
        let curveR = CharacteristicCurve(dMin: 0.12, dMax: 2.35, speedLogE: 0.05, gamma: 0.62)
        let curveG = CharacteristicCurve(dMin: 0.12, dMax: 2.45, speedLogE: 0.0, gamma: 0.64)
        let curveB = CharacteristicCurve(dMin: 0.14, dMax: 2.40, speedLogE: -0.05, gamma: 0.66)
        var s = FilmStock(
            id: "ember640t",
            name: "Ember 640T",
            iso: 640,
            type: .color,
            summary: "Tungsten-balanced colour negative without anti-halation backing. Warm, glowing highlights, teal shadows, loose grain.",
            colorTemperatureKelvin: 3200,
            sensitivityMatrix: Matrix3x3(
                [0.92, 0.10, -0.02],
                [0.06, 0.86, 0.08],
                [-0.02, 0.12, 0.90]
            ),
            layers: [
                EmulsionLayer(channel: .blue, depthMicrometers: 3, thicknessMicrometers: 4,
                              cellMicrometers: 6.0, crystalsPerCell: 3, cloudRadiusMicrometers: 3.4,
                              radiusSpread: 0.30, sizeSensitivity: 0.45, curve: curveB,
                              dyeDisplayRGB: [0.25, 0.45, 1.0]),
                EmulsionLayer(channel: .green, depthMicrometers: 9, thicknessMicrometers: 5,
                              cellMicrometers: 6.5, crystalsPerCell: 3, cloudRadiusMicrometers: 3.9,
                              radiusSpread: 0.32, sizeSensitivity: 0.45, curve: curveG,
                              dyeDisplayRGB: [0.25, 1.0, 0.35]),
                EmulsionLayer(channel: .red, depthMicrometers: 16, thicknessMicrometers: 6,
                              cellMicrometers: 7.0, crystalsPerCell: 3, cloudRadiusMicrometers: 4.5,
                              radiusSpread: 0.34, sizeSensitivity: 0.45, curve: curveR,
                              dyeDisplayRGB: [1.0, 0.25, 0.2]),
            ],
            halation: HalationParameters(
                threshold: 2.2,
                remjetFactor: 0.0,
                backReflection: 0.55,
                radiiMicrometers: [70, 180, 420],
                radiusWeights: [0.45, 0.35, 0.20],
                layerWeights: Matrix3x3(
                    [1.00, 0.30, 0.10],   // red layer gets most of the reflected light
                    [0.10, 0.08, 0.02],
                    [0.00, 0.01, 0.01]
                )
            ),
            negativeMaskRGB: [0.60, 0.25, 0.12],
            scanWindowLogE: [-1.6, 1.9],
            scanDefaults: ScanParameters(exposureEV: 0, contrast: 1.12, blackPoint: 0.02, whitePoint: 1.0,
                                         saturation: 0.95, whiteBalanceKelvin: 3200),
            accentRGB: [0.96, 0.55, 0.22]
        )
        s.family = "Negative · Tungsten cine"
        return s
    }()

    /// Fictional stock with inverted wavelength physics: blue light penetrates
    /// deepest and reflects, so halation is blue/cyan and the blue record is at the bottom.
    static let inverse640T: FilmStock = {
        let curveR = CharacteristicCurve(dMin: 0.14, dMax: 2.35, speedLogE: -0.02, gamma: 0.64)
        let curveG = CharacteristicCurve(dMin: 0.12, dMax: 2.45, speedLogE: 0.0, gamma: 0.64)
        let curveB = CharacteristicCurve(dMin: 0.12, dMax: 2.40, speedLogE: 0.06, gamma: 0.62)
        var s = FilmStock(
            id: "inverse640t",
            name: "Inverse 640T",
            iso: 640,
            type: .color,
            summary: "Impossible film: short wavelengths behave like long ones. Cold city light, blue-cyan halation, swapped scattering.",
            colorTemperatureKelvin: 3200,
            sensitivityMatrix: Matrix3x3(
                [0.84, 0.06, 0.10],
                [0.04, 0.84, 0.14],
                [0.10, 0.12, 0.92]
            ),
            layers: [
                EmulsionLayer(channel: .red, depthMicrometers: 3, thicknessMicrometers: 4,
                              cellMicrometers: 6.0, crystalsPerCell: 3, cloudRadiusMicrometers: 3.4,
                              radiusSpread: 0.30, sizeSensitivity: 0.45, curve: curveR,
                              dyeDisplayRGB: [1.0, 0.25, 0.2]),
                EmulsionLayer(channel: .green, depthMicrometers: 9, thicknessMicrometers: 5,
                              cellMicrometers: 6.5, crystalsPerCell: 3, cloudRadiusMicrometers: 3.9,
                              radiusSpread: 0.32, sizeSensitivity: 0.45, curve: curveG,
                              dyeDisplayRGB: [0.25, 1.0, 0.35]),
                EmulsionLayer(channel: .blue, depthMicrometers: 16, thicknessMicrometers: 6,
                              cellMicrometers: 7.0, crystalsPerCell: 3, cloudRadiusMicrometers: 4.5,
                              radiusSpread: 0.34, sizeSensitivity: 0.45, curve: curveB,
                              dyeDisplayRGB: [0.25, 0.45, 1.0]),
            ],
            halation: HalationParameters(
                threshold: 2.2,
                remjetFactor: 0.0,
                backReflection: 0.55,
                radiiMicrometers: [70, 180, 420],
                radiusWeights: [0.45, 0.35, 0.20],
                layerWeights: Matrix3x3(
                    [0.02, 0.02, 0.00],
                    [0.02, 0.10, 0.16],
                    [0.10, 0.30, 1.00]    // blue layer gets most of the reflected light
                )
            ),
            negativeMaskRGB: [0.55, 0.27, 0.14],
            scanWindowLogE: [-1.6, 1.9],
            scanDefaults: ScanParameters(exposureEV: 0, contrast: 1.12, blackPoint: 0.02, whitePoint: 1.0,
                                         saturation: 0.95, whiteBalanceKelvin: 3200),
            accentRGB: [0.30, 0.72, 1.0]
        )
        s.family = "Negative · Experimental"
        return s
    }()

    /// Hard black-and-white stock: one panchromatic silver layer, coarse grain.
    static let nocturneBW: FilmStock = {
        let curve = CharacteristicCurve(dMin: 0.18, dMax: 2.6, speedLogE: 0.1, gamma: 0.9)
        var s = FilmStock(
            id: "nocturnebw",
            name: "Nocturne BW",
            iso: 1600,
            type: .blackAndWhite,
            summary: "Panchromatic black-and-white with hard contrast, deep shadows and coarse silver grain.",
            colorTemperatureKelvin: 5500,
            sensitivityMatrix: Matrix3x3(
                [0.30, 0.59, 0.11],
                [0.30, 0.59, 0.11],
                [0.30, 0.59, 0.11]
            ),
            layers: [
                EmulsionLayer(channel: .red, depthMicrometers: 7, thicknessMicrometers: 10,
                              cellMicrometers: 6.0, crystalsPerCell: 3, cloudRadiusMicrometers: 4.2,
                              radiusSpread: 0.42, sizeSensitivity: 0.55, curve: curve,
                              dyeDisplayRGB: [0.92, 0.92, 0.95], grainSheets: 38),
            ],
            halation: HalationParameters(
                threshold: 2.6,
                remjetFactor: 0.55,
                backReflection: 0.45,
                radiiMicrometers: [60, 150, 360],
                radiusWeights: [0.5, 0.35, 0.15],
                layerWeights: Matrix3x3([0.6, 0.3, 0.1], [0, 0, 0], [0, 0, 0])
            ),
            negativeMaskRGB: [0.78, 0.78, 0.76],
            scanWindowLogE: [-1.4, 1.6],
            scanDefaults: ScanParameters(exposureEV: 0, contrast: 1.3, blackPoint: 0.04, whitePoint: 0.98,
                                         saturation: 0, whiteBalanceKelvin: 5500),
            accentRGB: [0.85, 0.85, 0.88]
        )
        s.family = "B&W · Hard"
        return s
    }()
}
