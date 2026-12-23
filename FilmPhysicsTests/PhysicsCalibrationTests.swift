import CoreImage
import Foundation
import Testing
import simd
@testable import FilmPhysics

/// Checks the simulation against measured film instead of against itself.
struct PhysicsCalibrationTests {
    /// Diffuse visual RMS granularity × 1000: 48 µm aperture (≈ gaussian σ 12 µm) at net
    /// density ≈ 0.9 (1.0 gross), the three dye layers weighted as the eye sees them.
    static func rmsGranularity(_ stock: FilmStock, _ p: DevelopmentParameters) -> Float {
        let w = stock.isMono ? [Float(1)] : [0.30, 0.50, 0.20]   // red, green, blue records
        var variance: Float = 0
        for m in stock.layerModels(p) {
            var lo: Float = -4, hi: Float = 4
            for _ in 0..<40 {
                let x = (lo + hi) / 2
                if (m.expectedDevelopedDensity(logE: x) < 0.9) != m.reversal { lo = x } else { hi = x }
            }
            let logE = lo
            let v = (0..<900).map { i in
                CrystalField.density(at: SIMD2(Float(i % 30) * 61.3, Float(i / 30) * 67.7), layer: m,
                                     pixelSigma: 12, logExposure: { _ in logE })
            }
            let mean = v.reduce(0, +) / 900
            let layerVar = v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / 900
            let k = stock.isMono ? 1 : w[m.channel]
            variance += k * k * layerVar
        }
        return 1000 * sqrt(variance)
    }

    /// Published values: Ektachrome E100 8, Velvia 50 8–9, Tri-X 400 17.
    @Test func granularityMatchesPublishedFilms() {
        for stock in FilmStock.all where stock.optics == nil {   // data-sheet stocks: DataSheetTests
            let rms = Self.rmsGranularity(stock, .defaults(for: stock, seed: 3))
            // ISO 100 colour film ≈ 8.5, about 1.23× per stop; conventional B&W runs a little higher.
            let target = (stock.isMono ? 10 : 8.5) * pow(Float(stock.iso) / 100, 0.3)
            print("RMS", stock.name, rms, "target", target)
            #expect(rms > target * 0.7 && rms < target * 1.35, "\(stock.name): \(rms) vs \(target)")
        }
        var p = DevelopmentParameters.defaults(for: .universal100, seed: 3)
        let slow = Self.rmsGranularity(.universal100, p)
        p.filmISO = 800
        let ratio = Self.rmsGranularity(.universal100, p) / slow
        #expect(ratio > 1.5 && ratio < 2.3, "three stops faster: ×\(ratio)")
    }

    /// The same grey must print the same at every working size: the look preview is small,
    /// the final picture is not.
    @Test(arguments: [FilmStock.universal100, .vivant50R]) func toneDoesNotDependOnResolution(_ stock: FilmStock) async throws {
        let dev = try #require(FilmDeveloper.shared)
        let cs = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let grey = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, colorSpace: cs)!)
        var means: [SIMD4<Float>] = []
        for width in [300, 900, 1800] {
            let image = grey.cropped(to: CGRect(x: 0, y: 0, width: width, height: 200))
            let px = try await dev.developForTest(linear: image, stock: stock, parameters: .defaults(for: stock, seed: 5))
            means.append(px.reduce(.zero, +) / Float(px.count))
        }
        for m in means { #expect(simd_reduce_max(simd_abs(m - means[2])) < 0.004, "\(stock.name): \(means)") }
    }
}
