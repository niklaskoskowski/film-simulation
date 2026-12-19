import CoreImage
import Foundation
import Testing
import simd
@testable import FilmPhysics

/// Image tests running the real Metal pipeline on synthetic linear scenes.
struct PipelineImageTests {
    let size = 512

    /// Black frame with a small, very bright light in the middle.
    func pointLight() -> CIImage {
        let black = CIImage(color: CIColor(red: 0.002, green: 0.002, blue: 0.002)).cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
        let light = CIImage(color: CIColor(red: 40, green: 40, blue: 40, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!)
            .cropped(to: CGRect(x: size / 2 - 4, y: size / 2 - 4, width: 8, height: 8))
        return light.composited(over: black)
    }

    func pixel(_ px: [SIMD4<Float>], _ x: Int, _ y: Int) -> SIMD4<Float> { px[y * size + x] }

    /// Average over a ring around the centre.
    func ring(_ px: [SIMD4<Float>], radius: Int) -> SIMD3<Float> {
        var acc = SIMD3<Float>.zero
        var n: Float = 0
        for a in 0..<64 {
            let ang = Float(a) / 64 * 2 * .pi
            let x = size / 2 + Int(cos(ang) * Float(radius)), y = size / 2 + Int(sin(ang) * Float(radius))
            let p = pixel(px, x, y)
            acc += SIMD3(p.x, p.y, p.z)
            n += 1
        }
        return acc / n
    }

    func develop(_ img: CIImage, _ stock: FilmStock, halation: Float = 1, seed: UInt32 = 11) async throws -> [SIMD4<Float>] {
        let dev = try #require(FilmDeveloper.shared)
        var p = DevelopmentParameters.defaults(for: stock, seed: seed)
        p.halationScale = halation
        return try await dev.developForTest(linear: img, stock: stock, parameters: p)
    }

    @Test func warmStockShowsRedHalationAroundLight() async throws {
        let with = try await develop(pointLight(), .ember640T)
        let without = try await develop(pointLight(), .ember640T, halation: 0)
        #expect(with.count == size * size)
        let r1 = ring(with, radius: 7), r0 = ring(without, radius: 7)
        // Halation adds light around the source…
        #expect(r1.x > r0.x * 1.5 + 0.002, "with \(r1) without \(r0)")
        // …and it is warm (red dominates blue).
        #expect(r1.x > r1.z * 1.3)
    }

    @Test func inverseStockShowsBlueHalation() async throws {
        let px = try await develop(pointLight(), .inverse640T)
        let r = ring(px, radius: 7)
        #expect(r.z > r.x * 1.3)
    }

    @Test func blackAndWhiteHasNoColour() async throws {
        let colourful = CIImage(color: CIColor(red: 0.05, green: 0.3, blue: 0.9)).cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
        let px = try await develop(colourful.composited(over: pointLight()), .nocturneBW)
        var maxDiff: Float = 0
        for i in stride(from: 0, to: px.count, by: 97) {
            let p = px[i]
            maxDiff = max(maxDiff, abs(p.x - p.y), abs(p.y - p.z))
        }
        #expect(maxDiff < 0.01)
    }

    @Test func sameSeedIsReproducible() async throws {
        let wedge = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: CGFloat(size), y: 0),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0), "inputColor1": CIColor(red: 1, green: 1, blue: 1),
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
        let a = try await develop(wedge, .ember640T, seed: 3)
        let b = try await develop(wedge, .ember640T, seed: 3)
        let c = try await develop(wedge, .ember640T, seed: 4)
        #expect(a == b)
        #expect(a != c)
    }
}
