import Foundation
import simd

/// The film library. Every stock is a set of physical parameters (crystal sizes,
/// threshold distributions, spectral cross-talk, anti-halation backing, process);
/// the look follows from the simulation, not from a colour lookup.
/// Names are our own; the families mirror classic analog film types.
extension FilmStock {
    static let all: [FilmStock] = [
        .universal100, .fjColorC200, .csCine800,
        .street400N, .summer200N,
        .silverline100, .nocturneBW,
    ]

    /// No longer offered. Kept so frames and recipes made with them still open, keep their
    /// look and can be developed again.
    static let retired: [FilmStock] = [
        .avenue400, .meridian100R, .vivant50R, .aster100R, .archive64R,
        .studio160N, .cine250D, .ember640T, .inverse640T,
    ]
    var isRetired: Bool { Self.retired.contains { $0.id == id } }

    static func stock(id: String) -> FilmStock {
        all.first { $0.id == id } ?? retired.first { $0.id == id } ?? .universal100
    }

    // MARK: Builders

    /// Grain geometry by speed: faster emulsions have bigger, fewer crystals and bigger
    /// dye clouds. `sheets` = independent crystal sheets per layer (crystal count through
    /// the layer): slow films pack more crystals, so their density fluctuates less.
    /// Calibrated against data-sheet RMS granularity, not by eye.
    private struct Grain {
        var cell: Float, radius: Float, spread: Float, sheets: Float
        static func forISO(_ iso: Int) -> Grain {
            switch iso {
            case ..<80: Grain(cell: 4.0, radius: 2.3, spread: 0.26, sheets: 50)
            case ..<150: Grain(cell: 4.5, radius: 2.6, spread: 0.28, sheets: 42)
            case ..<300: Grain(cell: 5.2, radius: 3.0, spread: 0.30, sheets: 36)
            case ..<500: Grain(cell: 5.8, radius: 3.4, spread: 0.32, sheets: 30)
            default: Grain(cell: 6.5, radius: 3.9, spread: 0.34, sheets: 24)
            }
        }
    }

    /// Three-layer colour film. Curves are (dMin, dMax, speed, gamma) for the R, G, B records.
    private static func colour(
        id: String, name: String, iso: Int, family: String, summary: String,
        process: FilmProcess, kelvin: Float,
        matrix: Matrix3x3,
        curves: [CharacteristicCurve],   // R, G, B
        antiHalation: Float, backReflection: Float = 0.5, halationThreshold: Float = 2.2,
        mask: SIMD3<Float>, window: SIMD2<Float>, sheets: SIMD3<Float>? = nil, scan: ScanParameters
    ) -> FilmStock {
        let g = Grain.forISO(iso)
        let layerSpec: [(LayerChannel, Float, Float, Float, SIMD3<Float>)] = [
            (.blue, 3, 4, 1.00, [0.25, 0.45, 1.0]),
            (.green, 9, 5, 1.08, [0.25, 1.0, 0.35]),
            (.red, 16, 6, 1.16, [1.0, 0.25, 0.2]),
        ]
        let layers = layerSpec.map { ch, depth, thick, k, dye in
            EmulsionLayer(channel: ch, depthMicrometers: depth, thicknessMicrometers: thick,
                          cellMicrometers: g.cell * k, crystalsPerCell: 3,
                          cloudRadiusMicrometers: g.radius * k, radiusSpread: g.spread + 0.02 * (k - 1) * 10,
                          sizeSensitivity: 0.45, curve: curves[ch.rawValue], dyeDisplayRGB: dye,
                          grainSheets: sheets?[ch.rawValue] ?? g.sheets)
        }
        var s = FilmStock(
            id: id, name: name, iso: iso, type: .color, summary: summary,
            colorTemperatureKelvin: kelvin, sensitivityMatrix: matrix, layers: layers,
            halation: HalationParameters(
                threshold: halationThreshold, remjetFactor: antiHalation, backReflection: backReflection,
                radiiMicrometers: [70, 180, 420], radiusWeights: [0.45, 0.35, 0.20],
                layerWeights: Matrix3x3([1.00, 0.30, 0.10], [0.10, 0.08, 0.02], [0.00, 0.01, 0.01])),
            negativeMaskRGB: mask, scanWindowLogE: window, scanDefaults: scan,
            accentRGB: [1, 1, 1])
        s.process = process
        s.family = family
        return s
    }

    private static func slideCurves(gamma: SIMD3<Float>, speed: SIMD3<Float>, dMax: Float = 3.4) -> [CharacteristicCurve] {
        (0..<3).map { CharacteristicCurve(dMin: 0.12, dMax: dMax, speedLogE: speed[$0], gamma: gamma[$0]) }
    }

    private static func negCurves(gamma: SIMD3<Float>, speed: SIMD3<Float>) -> [CharacteristicCurve] {
        [CharacteristicCurve(dMin: 0.12, dMax: 2.35, speedLogE: speed.x, gamma: gamma.x),
         CharacteristicCurve(dMin: 0.12, dMax: 2.45, speedLogE: speed.y, gamma: gamma.y),
         CharacteristicCurve(dMin: 0.14, dMax: 2.40, speedLogE: speed.z, gamma: gamma.z)]
    }

    /// Clear slide base, slightly bluish-grey.
    private static let slideBase: SIMD3<Float> = [0.92, 0.92, 0.91]
    /// Reversal mapping chosen so mid-grey projects at ≈18 % (see FilmPhysicsTests).
    private static let slideWindow: SIMD2<Float> = [-1.3, 0.7]
    /// Base + orange mask transmission of C-41 film (densities ≈ 0.22 / 0.60 / 0.92).
    private static let orangeMask: SIMD3<Float> = [0.60, 0.25, 0.12]

    // MARK: Default

    /// Balanced everyday street negative: neutral grey, gentle warmth in skin and
    /// highlights, medium contrast, ISO 400 grain and a thin anti-halation layer, so
    /// street lights and bright windows get a soft red-orange glow.
    static let avenue400 = colour(
        id: "avenue400", name: "Avenue 400", iso: 400, family: "Negative · Street",
        summary: "Balanced everyday film for the street. Neutral greys, natural skin, medium contrast, fine 400 grain and a soft halation glow around bright lights.",
        process: .negative, kelvin: 5500,
        matrix: Matrix3x3([0.95, 0.07, -0.02], [0.04, 0.92, 0.04], [-0.02, 0.09, 0.93]),
        curves: negCurves(gamma: [0.63, 0.64, 0.63], speed: [-0.02, 0.0, 0.02]),
        antiHalation: 0.45, backReflection: 0.5, halationThreshold: 2.4,
        mask: orangeMask, window: [-1.65, 1.95],
        scan: ScanParameters(contrast: 1.0, blackPoint: 0.025, saturation: 0.92, whiteBalanceKelvin: 5500))

    /// All-round negative for a clean, modern look close to a good digital RAW edit:
    /// fine ISO 100 grain, bright print whites, firm but open shadows, a little
    /// more colour separation and a touch of warmth. Thick anti-halation backing.
    static let universal100 = colour(
        id: "universal100", name: "Universal 100", iso: 100, family: "Negative · Universal",
        summary: "Clean all-round negative. Bright whites, punchy but open shadows, rich clear colour, fine grain and only a faint glow. Close to a well-edited digital RAW.",
        process: .negative, kelvin: 5500,
        matrix: Matrix3x3([1.03, 0.00, -0.03], [0.01, 1.00, -0.01], [-0.03, 0.03, 1.00]),
        curves: negCurves(gamma: [0.63, 0.64, 0.63], speed: [-0.02, 0.0, 0.02]),
        antiHalation: 0.75, backReflection: 0.5, halationThreshold: 2.6,
        mask: orangeMask, window: [-1.65, 1.95],
        // Print brighter than a lab default: whites land near paper white like an edited RAW,
        // the black point keeps shadows from going milky.
        scan: ScanParameters(contrast: 1.12, blackPoint: 0.025, whitePoint: 0.8, saturation: 1.06,
                             whiteBalanceKelvin: 5600))

    // MARK: Rebuilt from a data sheet

    /// A measured record as slow + fast crystals: density, centre and width of each.
    private static func record(_ slow: Float, _ mu: Float, _ sigma: Float,
                               _ fast: Float, _ fastMu: Float, _ fastSigma: Float) -> CharacteristicCurve {
        let range = slow + fast
        return CharacteristicCurve(dMin: 0.10, dMax: 0.10 + range, speedLogE: mu, gamma: range * 0.398_942_3 / sigma,
                                   fast: FastCrystals(share: fast / range, speedLogE: fastMu, sigma: fastSigma))
    }

    /// Japanese ISO 200 consumer negative, rebuilt from the maker's published measurements:
    /// - characteristic curves traced from the plot (log H −1.3 = mid-grey at ISO 200), each
    ///   record as fast + slow crystals, RMS error below 0.01 density,
    /// - colour from the spectral sensitivity curves: the matrix that maps linear sRGB to the
    ///   three records over 500 reflectances under daylight,
    /// - MTF curve and RMS granularity 4,
    /// - base density / mask from the D-min values.
    /// Not on the sheet, so estimated: halation strength and how the print is made.
    static let fjColorC200: FilmStock = {
        var s = colour(
            id: "pacific200n", name: "FJ-Color C200", iso: 200, family: "Negative · Daylight",
            summary: "ISO 200 consumer negative rebuilt from published measurements: its real density curves, colour sensitivity, sharpness and very fine grain. Natural skin, clean greens, wide latitude.",
            process: .negative, kelvin: 5500,
            matrix: Matrix3x3([0.757, 0.180, 0.063], [0.048, 0.896, 0.056], [0.026, 0.090, 0.884]),
            curves: [record(1.951, 0.638, 1.191, 0.207, -0.946, 0.424),
                     record(1.977, 0.981, 1.131, 0.517, -0.779, 0.505),
                     record(1.901, 1.173, 1.116, 0.750, -0.665, 0.600)],
            antiHalation: 0.88, mask: [0.957, 0.486, 0.239], window: [-2.0, 1.6],
            sheets: [297, 297, 297],
            scan: ScanParameters(contrast: 1.08, blackPoint: 0.025, whitePoint: 0.84, saturation: 1.25, whiteBalanceKelvin: 5500))
        s.optics = MeasuredOptics(scatterLength: [3.24, 3.24, 3.24], inhibitorSpread: 80, own: 0.17, cross: 0.03)
        return s
    }()

    /// How much steeper the cinema film gets in C-41 instead of its own ECN-2 process.
    static let crossProcessContrast: Float = 1.15

    /// Tungsten cinema negative without its black anti-halation backing, processed as C-41
    /// and rated 800. Rebuilt from Kodak's data sheet H-1-5219t for the film it is made of:
    /// - characteristic curves incl. shoulder (vector data, max error 0.006 density); mid-grey
    ///   sits at log H −1.7, i.e. EI 800 instead of 500,
    /// - colour matrix from the spectral sensitivity curves, fitted from 3200 to 5500 K so
    ///   daylight shifts blue-cyan as on the real film,
    /// - MTF and RMS granularity of each record (blue is the coarsest and softest).
    /// Not measured, so estimated: C-41 contrast (+15 %), halation strength, the print.
    static let csCine800: FilmStock = {
        let k = crossProcessContrast
        var s = colour(
            id: "cscine800", name: "CS-Cine 800", iso: 800, family: "Negative · Tungsten cine",
            summary: "Tungsten cinema negative without its backing layer: lights glow red-orange, daylight turns blue, long highlights. Rebuilt from the maker's published measurements. Made for the night.",
            process: .negative, kelvin: 3200,
            matrix: Matrix3x3([0.899, 0.079, 0.028], [0.074, 0.896, 0.029], [0.093, 0.133, 0.938]),
            curves: [record(1.448, 1.005, 1.258 / k, 0.366, -0.707, 0.585 / k),
                     record(1.722, 1.075, 1.287 / k, 0.449, -0.663, 0.583 / k),
                     record(1.670, 1.002, 1.252 / k, 0.392, -0.686, 0.500 / k)],
            antiHalation: 0, backReflection: 0.55, halationThreshold: 2.2,
            mask: [0.834, 0.338, 0.186], window: [-2.0, 1.8],
            sheets: [293, 250, 29],
            scan: ScanParameters(contrast: 1.12, blackPoint: 0.025, whitePoint: 0.86, saturation: 1.25, whiteBalanceKelvin: 3200))
        s.optics = MeasuredOptics(scatterLength: [3.03, 3.46, 5.30], inhibitorSpread: 28, own: 0.18, cross: 0.02)
        return s
    }()

    // MARK: Slide (reversal) films

    /// Standard daylight slide film: neutral, clean, moderate saturation.
    static let meridian100R = colour(
        id: "meridian100r", name: "Meridian 100R", iso: 100, family: "Slide · Standard",
        summary: "Daylight slide film. Neutral colour, clean whites, fine grain and the short latitude of a transparency.",
        process: .reversal, kelvin: 5500,
        matrix: Matrix3x3([1.04, -0.05, 0.01], [-0.04, 1.06, -0.02], [0.00, -0.06, 1.06]),
        curves: slideCurves(gamma: [1.60, 1.60, 1.62], speed: [-0.35, -0.35, -0.34]),
        antiHalation: 0.92, mask: slideBase, window: slideWindow,
        scan: ScanParameters(contrast: 1.0, saturation: 0.92, whiteBalanceKelvin: 5500))

    /// Vivid slide film: interlayer inhibition separates the records strongly.
    static let vivant50R = colour(
        id: "vivant50r", name: "Vivant 50R", iso: 50, family: "Slide · Vivid",
        summary: "Very saturated landscape slide film. Strong interlayer effects push colours apart, deep blacks, the finest grain.",
        process: .reversal, kelvin: 5500,
        matrix: Matrix3x3([1.20, -0.17, -0.03], [-0.11, 1.22, -0.11], [-0.02, -0.17, 1.19]),
        curves: slideCurves(gamma: [1.85, 1.85, 1.88], speed: [-0.33, -0.35, -0.33], dMax: 3.6),
        antiHalation: 0.95, mask: slideBase, window: slideWindow,
        scan: ScanParameters(contrast: 1.02, saturation: 1.0, whiteBalanceKelvin: 5500))

    /// Soft slide film for skin: lower gamma, gentle separation, warm.
    static let aster100R = colour(
        id: "aster100r", name: "Aster 100R", iso: 100, family: "Slide · Soft",
        summary: "Portrait slide film. Softer curve, smooth skin tones, slightly warm, restrained saturation.",
        process: .reversal, kelvin: 5500,
        matrix: Matrix3x3([1.02, 0.00, -0.02], [0.02, 0.98, 0.00], [0.00, 0.02, 0.96]),
        curves: slideCurves(gamma: [1.36, 1.36, 1.32], speed: [-0.38, -0.36, -0.32]),
        antiHalation: 0.92, mask: slideBase, window: slideWindow,
        scan: ScanParameters(contrast: 0.95, saturation: 0.88, whiteBalanceKelvin: 5300))

    /// Classic muted slide: positive cross-talk dulls greens and blues, reds stay strong.
    static let archive64R = colour(
        id: "archive64r", name: "Archive 64R", iso: 64, family: "Slide · Classic",
        summary: "Documentary slide film. Muted greens and cyan skies, firm reds, hard shadows. Looks like an old magazine archive.",
        process: .reversal, kelvin: 5500,
        matrix: Matrix3x3([0.96, 0.08, -0.04], [0.12, 0.80, 0.08], [0.02, 0.16, 0.82]),
        curves: slideCurves(gamma: [1.72, 1.62, 1.78], speed: [-0.37, -0.33, -0.31]),
        antiHalation: 0.95, mask: slideBase, window: slideWindow,
        scan: ScanParameters(contrast: 1.0, saturation: 0.82, whiteBalanceKelvin: 5700))

    // MARK: Colour negative films

    /// Professional portrait negative: low contrast, wide latitude, fine grain.
    static let studio160N = colour(
        id: "studio160n", name: "Studio 160N", iso: 160, family: "Negative · Portrait",
        summary: "Professional portrait negative. Low contrast, huge latitude, soft natural skin and fine grain.",
        process: .negative, kelvin: 5500,
        matrix: Matrix3x3([0.95, 0.07, -0.02], [0.05, 0.90, 0.05], [-0.01, 0.08, 0.93]),
        curves: negCurves(gamma: [0.54, 0.55, 0.56], speed: [0.02, 0.0, -0.02]),
        antiHalation: 0.9, mask: orangeMask, window: [-1.7, 2.0],
        scan: ScanParameters(contrast: 0.98, blackPoint: 0.02, saturation: 0.88, whiteBalanceKelvin: 5500))

    /// Consumer negative: punchier, cool-green shadows, visible grain.
    static let street400N = colour(
        id: "street400n", name: "Street 400N", iso: 400, family: "Negative · Everyday",
        summary: "Everyday 400 negative. Punchy, green-cyan shadows, crisp blues, visible grain.",
        process: .negative, kelvin: 5500,
        matrix: Matrix3x3([0.93, 0.09, -0.02], [0.04, 0.92, 0.04], [-0.02, 0.10, 0.92]),
        curves: negCurves(gamma: [0.66, 0.70, 0.68], speed: [0.06, -0.08, 0.0]),
        antiHalation: 0.8, mask: orangeMask, window: [-1.6, 1.9],
        scan: ScanParameters(contrast: 1.04, blackPoint: 0.03, saturation: 0.95, whiteBalanceKelvin: 5500))

    /// Warm consumer negative: red record fast, blue record slow.
    static let summer200N = colour(
        id: "summer200n", name: "Summer 200N", iso: 200, family: "Negative · Warm",
        summary: "Warm holiday negative. Golden highlights, rich reds and yellows, nostalgic and forgiving.",
        process: .negative, kelvin: 5500,
        matrix: Matrix3x3([0.97, 0.06, -0.03], [0.05, 0.90, 0.05], [-0.02, 0.10, 0.90]),
        curves: negCurves(gamma: [0.66, 0.64, 0.60], speed: [-0.10, -0.02, 0.10]),
        antiHalation: 0.8, mask: orangeMask, window: [-1.6, 1.9],
        scan: ScanParameters(contrast: 1.02, blackPoint: 0.03, saturation: 0.98, whiteBalanceKelvin: 5400))

    /// Daylight cinema negative with remjet: flat, wide, no halation, low saturation.
    static let cine250D = colour(
        id: "cine250d", name: "Cine 250D", iso: 250, family: "Negative · Cinema",
        summary: "Daylight motion-picture negative with remjet backing. Flat and wide, muted colour, no halation: made for grading.",
        process: .negative, kelvin: 5500,
        matrix: Matrix3x3([0.94, 0.08, -0.02], [0.06, 0.88, 0.06], [-0.01, 0.10, 0.91]),
        curves: negCurves(gamma: [0.50, 0.52, 0.52], speed: [0.0, 0.0, 0.0]),
        antiHalation: 1.0, mask: [0.58, 0.24, 0.115], window: [-1.8, 2.1],
        scan: ScanParameters(contrast: 0.9, blackPoint: 0.01, saturation: 0.78, whiteBalanceKelvin: 5500))

    // MARK: Black-and-white

    /// Fine-grain panchromatic: smooth tones, long scale.
    static let silverline100: FilmStock = {
        let curve = CharacteristicCurve(dMin: 0.10, dMax: 2.4, speedLogE: 0.0, gamma: 0.68)
        var s = FilmStock(
            id: "silverline100", name: "Silverline 100", iso: 100, type: .blackAndWhite,
            summary: "Fine-grain panchromatic black-and-white. Long smooth tonal scale, deep but open shadows.",
            colorTemperatureKelvin: 5500,
            sensitivityMatrix: Matrix3x3([0.27, 0.62, 0.11], [0.27, 0.62, 0.11], [0.27, 0.62, 0.11]),
            layers: [EmulsionLayer(channel: .red, depthMicrometers: 7, thicknessMicrometers: 9,
                                   cellMicrometers: 4.6, crystalsPerCell: 3, cloudRadiusMicrometers: 2.9,
                                   radiusSpread: 0.30, sizeSensitivity: 0.5, curve: curve,
                                   dyeDisplayRGB: [0.92, 0.92, 0.95], grainSheets: 77)],
            halation: HalationParameters(threshold: 2.6, remjetFactor: 0.85, backReflection: 0.45,
                                         radiiMicrometers: [60, 150, 360], radiusWeights: [0.5, 0.35, 0.15],
                                         layerWeights: Matrix3x3([0.6, 0.3, 0.1], [0, 0, 0], [0, 0, 0])),
            negativeMaskRGB: [0.90, 0.90, 0.88], scanWindowLogE: [-1.6, 1.8],
            scanDefaults: ScanParameters(contrast: 1.08, blackPoint: 0.02, whitePoint: 1.0, saturation: 0, whiteBalanceKelvin: 5500),
            accentRGB: [1, 1, 1])
        s.family = "B&W · Fine"
        return s
    }()
}
