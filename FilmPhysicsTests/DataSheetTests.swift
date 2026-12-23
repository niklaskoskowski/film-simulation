import CoreImage
import Foundation
import Testing
import simd
@testable import FilmPhysics

/// Pacific 200N against the published measurements it is rebuilt from.
struct DataSheetTests {
    let stock = FilmStock.pacific200N
    /// Status M densities read from the characteristic curves: log H, then R, G, B.
    static let curves: [(Float, SIMD3<Float>)] = [
        (-3.26, [0.153, 0.431, 0.739]), (-2.91, [0.186, 0.451, 0.772]), (-2.56, [0.267, 0.538, 0.859]),
        (-2.21, [0.427, 0.725, 1.046]), (-1.85, [0.594, 0.930, 1.263]), (-1.51, [0.779, 1.143, 1.509]),
        (-1.15, [0.994, 1.371, 1.749]), (-0.79, [1.221, 1.602, 1.981]), (-0.44, [1.445, 1.834, 2.209]),
        (-0.09, [1.652, 2.066, 2.441]),
    ]

    @Test func densityFollowsTheMeasuredCurves() {
        let mask = SIMD3<Float>(-log10(stock.negativeMaskRGB.x), -log10(stock.negativeMaskRGB.y), -log10(stock.negativeMaskRGB.z))
        let models = stock.layerModels(.defaults(for: stock, seed: 11))
        var worst: Float = 0
        for (logH, measured) in Self.curves {
            for m in models {
                let c = m.channel
                let expected = mask[c] + m.dMin + m.expectedDevelopedDensity(logE: logH + 1.3)
                worst = max(worst, abs(expected - measured[c]))
                // … and so does the crystal field itself, not only its formula.
                var sum: Float = 0
                for i in 0..<250 {
                    sum += CrystalField.density(at: SIMD2(Float(i % 25) * 53.1, Float(i / 25) * 47.9), layer: m,
                                                pixelSigma: 12, logExposure: { _ in logH + 1.3 })
                }
                #expect(abs(mask[c] + sum / 250 - measured[c]) < 0.04)
            }
        }
        print("SHEET worst density error", worst)
        #expect(worst < 0.03)
    }

    /// Without the shrinking of the fluctuation the raw crystals must average to the same curve.
    @Test func fastAndSlowCrystalsAverageToTheCurve() {
        for layer in stock.layers {
            var l = layer
            l.grainSheets = 1
            let m = LayerModel(layer: l, grainScale: 1, seed: 5)
            for logE: Float in [-1.2, 0, 1] {
                var sum: Float = 0
                for i in 0..<900 {
                    sum += CrystalField.density(at: SIMD2(Float(i % 30) * 61.3, Float(i / 30) * 67.7), layer: m,
                                                pixelSigma: 12, logExposure: { _ in logE })
                }
                #expect(abs(sum / 900 - m.dMin - m.expectedDevelopedDensity(logE: logE)) < 0.04)
            }
        }
    }

    @Test func granularityIsFour() {
        let rms = PhysicsCalibrationTests.rmsGranularity(stock, .defaults(for: stock, seed: 3))
        print("SHEET rms", rms)
        #expect(abs(rms - 4) < 0.4)
    }

    /// MTF read from the plot, relative to very coarse detail.
    @Test func sharpnessFollowsTheMeasuredMTF() async throws {
        func contrast(_ cyclesPerMm: Float) async throws -> Float {
            let k = 2 * Float.pi * cyclesPerMm * 0.006
            let out = try await EmulsionOpticsTests.columns(stock, EmulsionOpticsTests.image(6000, 16) { x in
                SIMD3(repeating: 0.18 * (1 + 0.08 * sin(k * Float(x))))
            })
            var s: Float = 0, c: Float = 0
            for x in 500..<5500 {
                let v = simd_dot(out[x], EmulsionOpticsTests.luma)
                s += v * sin(k * Float(x)); c += v * cos(k * Float(x))
            }
            return sqrt(s * s + c * c)
        }
        let coarse = try await contrast(0.4)
        for (f, sheet) in [(Float(5), Float(1.18)), (10, 1.15), (20, 1.0), (30, 0.82), (50, 0.58), (70, 0.405)] {
            let m = try await contrast(f) / coarse
            print("SHEET MTF", f, m, "sheet", sheet)
            #expect(abs(m - sheet) < 0.08, "\(f) cycles/mm: \(m), sheet \(sheet)")
        }
    }
}
