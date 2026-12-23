import CoreImage
import Foundation
import Testing
import simd
@testable import FilmPhysics

/// Scatter and development inhibitors: the picture must get crisper, never softer.
struct EmulsionOpticsTests {
    static let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)
    static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    static func image(_ w: Int, _ h: Int, _ f: (Int) -> SIMD3<Float>) -> CIImage {
        let row = (0..<w).map { SIMD4<Float>(f($0), 1) }
        let px = (0..<h).flatMap { _ in row }
        return CIImage(bitmapData: px.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16,
                       size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: linear)
    }

    /// Column means of the developed picture, without grain.
    static func columns(_ stock: FilmStock, _ img: CIImage, edge: Float = 1) async throws -> [SIMD3<Float>] {
        let dev = try #require(FilmDeveloper.shared)
        var p = DevelopmentParameters.defaults(for: stock, seed: 2)
        p.grainAmount = 0
        p.halationScale = 0
        p.edgeEffect = edge
        let px = try await dev.developForTest(linear: img, stock: stock, parameters: p)
        let w = Int(img.extent.width), h = Int(img.extent.height), mid = h / 2
        return (0..<w).map { let v = px[mid * w + $0]; return SIMD3(v.x, v.y, v.z) }
    }

    /// Contrast of fine detail relative to coarse detail (an MTF), at 6 µm per pixel.
    @Test(arguments: [FilmStock.universal100, .vivant50R, .silverline100])
    func detailStaysCrisp(_ stock: FilmStock) async throws {
        let w = 6000
        func contrast(_ cyclesPerMm: Float) async throws -> Float {
            let k = 2 * Float.pi * cyclesPerMm * 0.006
            let out = try await Self.columns(stock, Self.image(w, 16) { x in SIMD3(repeating: 0.18 * (1 + 0.08 * sin(k * Float(x)))) })
            var s: Float = 0, c: Float = 0
            for x in 500..<5500 {
                let v = simd_dot(out[x], Self.luma)
                s += v * sin(k * Float(x)); c += v * cos(k * Float(x))
            }
            return sqrt(s * s + c * c)
        }
        let coarse = try await contrast(1)
        var line = "MTF \(stock.name):"
        for (f, least) in [(Float(10), Float(1.05)), (20, 1.1), (40, 1.05), (60, 0.95)] {
            let m = try await contrast(f) / coarse
            line += String(format: " %.0f c/mm %.2f", f, m)
            #expect(m > least && m < 1.6, "\(stock.name) at \(f) cycles/mm: \(m)")
        }
        print(line)
    }

    /// Flat greys keep their tone and neutrality; colours get a little cleaner.
    @Test func greysStayColoursSeparate() async throws {
        for stock in [FilmStock.universal100, .street400N, .vivant50R] {
            for v: Float in [0.02, 0.18, 0.7] {
                let img = Self.image(400, 100) { _ in SIMD3(repeating: v) }
                let on = try await Self.columns(stock, img)[200], off = try await Self.columns(stock, img, edge: 0)[200]
                let limit = 0.004 + 0.02 * off.max()
                #expect(simd_reduce_max(simd_abs(on - off)) < limit, "\(stock.name) grey \(v): \(off) → \(on)")
            }
            let sky = Self.image(400, 100) { _ in SIMD3(0.15, 0.25, 0.5) }
            let on = try await Self.columns(stock, sky)[200], off = try await Self.columns(stock, sky, edge: 0)[200]
            let ratio = ((on.max() - on.min()) / on.max()) / ((off.max() - off.min()) / off.max())
            print("SAT", stock.name, ratio)
            #expect(ratio > 1.0 && ratio < 1.25, "\(stock.name) saturation ×\(ratio)")
        }
    }

    /// A hard edge gets a subtle overshoot, not a glowing halo.
    @Test func hardEdgeOvershootIsSubtle() async throws {
        let out = try await Self.columns(.universal100, Self.image(6000, 16) { SIMD3(repeating: $0 < 3000 ? 0.03 : 0.4) })
        let y = out.map { simd_dot($0, Self.luma) }
        let over = y[2980..<3020].max()! / y[4500], under = y[2980..<3020].min()! / y[1500]
        print("EDGE over", over, "under", under)
        #expect(over > 1.01 && over < 1.25)
        #expect(under < 0.99 && under > 0.5)
    }
}
