import CoreImage
import Foundation
import Testing
import simd
@testable import FilmPhysics

/// FJ-Color C200 against the published measurements it is rebuilt from.
struct DataSheetTests {
    let stock = FilmStock.fjColorC200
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

    /// Contrast of a fine grey sine pattern in the developed picture, at 6 µm per pixel.
    static func contrast(_ stock: FilmStock, _ cyclesPerMm: Float) async throws -> Float {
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

    /// MTF read from the plot, relative to very coarse detail.
    @Test func sharpnessFollowsTheMeasuredMTF() async throws {
        let coarse = try await Self.contrast(stock, 0.4)
        for (f, sheet) in [(Float(5), Float(1.18)), (10, 1.15), (20, 1.0), (30, 0.82), (50, 0.58), (70, 0.405)] {
            let m = try await Self.contrast(stock, f) / coarse
            print("SHEET MTF", f, m, "sheet", sheet)
            #expect(abs(m - sheet) < 0.08, "\(f) cycles/mm: \(m), sheet \(sheet)")
        }
    }
}

/// CS-Cine 800 against Kodak H-1-5219t. The film runs in C-41, so its curves are the sheet's
/// with the contrast raised by `crossProcessContrast`; undone here for the comparison.
struct CinemaDataSheetTests {
    let stock = FilmStock.csCine800
    /// log H (lux-seconds), then status M densities R, G, B.
    static let curves: [(Float, SIMD3<Float>)] = [
        (-3.40, [0.216, 0.612, 0.861]), (-2.85, [0.324, 0.732, 0.969]), (-2.30, [0.538, 0.985, 1.225]),
        (-1.75, [0.787, 1.280, 1.513]), (-1.20, [1.038, 1.574, 1.796]), (-0.65, [1.290, 1.867, 2.083]),
        (-0.10, [1.531, 2.151, 2.361]), (0.45, [1.734, 2.397, 2.598]),
    ]

    @Test func densityFollowsTheSheetBeforeCrossProcessing() {
        var worst: Float = 0
        for (logH, measured) in Self.curves {
            for (c, channel) in [LayerChannel.red, .green, .blue].enumerated() {
                var curve = stock.layer(channel).curve
                curve.gamma /= FilmStock.crossProcessContrast
                curve.fast!.sigma *= FilmStock.crossProcessContrast
                let mask = -log10(stock.negativeMaskRGB[c])
                worst = max(worst, abs(mask + curve.dMin + curve.range * curve.developed(logH + 1.7) - measured[c]))
            }
        }
        print("CINE density error", worst)
        #expect(worst < 0.02)
    }

    /// Sheet: R 6.1, G 7.2, B 19.3 at net density 1; C-41 raises it with the contrast.
    @Test func eachRecordHasItsOwnGrain() {
        for m in stock.layerModels(.defaults(for: stock, seed: 3)) {
            var lo: Float = -4, hi: Float = 4
            for _ in 0..<40 {
                let x = (lo + hi) / 2
                if m.expectedDevelopedDensity(logE: x) < 1 { lo = x } else { hi = x }
            }
            let logE = lo
            let v = (0..<1600).map { i in
                CrystalField.density(at: SIMD2(Float(i % 40) * 61.3, Float(i / 40) * 67.7), layer: m, pixelSigma: 12,
                                     logExposure: { _ in logE })
            }
            let mean = v.reduce(0, +) / 1600
            let rms = 1000 * sqrt(v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / 1600)
            let target = [Float(6.1), 7.2, 19.3][m.channel] * FilmStock.crossProcessContrast
            print("CINE rms", m.channel, rms, "target", target)
            #expect(abs(rms - target) < 0.12 * target)
        }
    }

    /// The three records' MTF curves, weighted like the eye weighs them.
    @Test func sharpnessFollowsTheSheet() async throws {
        let sheet: [(Float, SIMD3<Float>)] = [(10, [1.061, 1.066, 0.988]), (20, [1.041, 0.985, 0.784]),
                                              (30, [0.867, 0.795, 0.573]), (50, [0.590, 0.529, 0.328])]
        let coarse = try await DataSheetTests.contrast(stock, 0.4)
        for (f, rgb) in sheet {
            let m = try await DataSheetTests.contrast(stock, f) / coarse
            let expected = simd_dot(rgb, Paper.lumaWeights)
            print("CINE MTF", f, m, "sheet", expected)
            #expect(abs(m - expected) < 0.09)
        }
    }

    /// Without its backing a bright lamp gets a red glow; the C200 with its backing hardly any.
    @Test func lampsGlowRed() async throws {
        func glow(_ s: FilmStock) async throws -> SIMD3<Float> {
            let dev = try #require(FilmDeveloper.shared)
            let img = EmulsionOpticsTests.image(1200, 300) { abs($0 - 600) < 12 ? SIMD3(repeating: 6) : SIMD3(repeating: 0.02) }
            func at(_ halation: Float) async throws -> SIMD3<Float> {
                var p = DevelopmentParameters.defaults(for: s, seed: 1)
                p.grainAmount = 0; p.halationScale = halation
                let v = try await dev.developForTest(linear: img, stock: s, parameters: p)[150 * 1200 + 617]
                return SIMD3(v.x, v.y, v.z)
            }
            return try await at(1) - at(0)
        }
        let cine = try await glow(.csCine800), c200 = try await glow(.fjColorC200)
        print("CINE glow", cine, "C200", c200)
        #expect(cine.x > 0.05 && cine.x > 3 * max(cine.y, cine.z))
        #expect(c200.x < 0.4 * cine.x)
    }
}

struct FilmListTests {
    @Test func onlyTheKeptFilmsAreOffered() {
        #expect(FilmStock.all.map(\.name) == ["Universal 100", "FJ-Color C200", "CS-Cine 800", "Street 400N",
                                              "Summer 200N", "Silverline 100", "Nocturne BW"])
        // Old frames still find their film.
        for s in FilmStock.retired { #expect(FilmStock.stock(id: s.id).id == s.id) }
        #expect(FilmStock.stock(id: "gone").id == FilmStock.universal100.id)
    }

    @Test @MainActor func recipesOfRemovedFilmsAreCleanedUp() {
        func recipe(_ name: String, _ s: FilmStock) -> FilmRecipe { FilmRecipe(name: name, parameters: .defaults(for: s, seed: 1)) }
        let mine = recipe("Mein Look", .archive64R)
        let out = RecipeStore.cleanedUp([RecipeStore.universal, recipe("Everyday Street", .avenue400), mine,
                                         recipe("City Night", .ember640T), recipe("Archive", .archive64R)])
        #expect(out.map(\.name) == ["Universal", "Everyday C200", "Mein Look", "City Night"])
        #expect(out.last?.stock.id == FilmStock.csCine800.id)
        #expect(RecipeStore.starters.allSatisfy { !$0.stock.isRetired })
    }
}
