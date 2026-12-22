import Testing
import simd
@testable import FilmPhysics

/// The Universal profile prints like an edited RAW: whites near paper white, open but
/// not milky shadows, mid-grey a little above 18 %.
struct UniversalToneTests {
    static func srgb(_ x: Float) -> Float { x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055 }

    static func render(_ stock: FilmStock, _ logE: Float) -> Float {
        let p = DevelopmentParameters.defaults(for: stock, seed: 1)
        let u = ScanModel.uniforms(stock: stock, parameters: p)
        var d = SIMD3<Float>(repeating: 0)
        for m in stock.layerModels(p) { d[m.channel] = m.dMin + m.expectedDevelopedDensity(logE: logE) }
        return srgb(simd_dot(ScanModel.scan(density: d, uniforms: u), SIMD3(0.2126, 0.7152, 0.0722)))
    }

    @Test func universalPrintsBrightWhitesAndOpenShadows() {
        let u = FilmStock.universal100, a = FilmStock.avenue400
        #expect(Self.render(u, 0.7) > 0.85)                 // sunlit white wall (≈90 % reflectance)
        #expect(Self.render(u, 0.7) > Self.render(a, 0.7) + 0.08)
        #expect(Self.render(u, 0) > 0.46 && Self.render(u, 0) < 0.56)
        #expect(Self.render(u, -2) < 0.06)                  // blacks stay black
        #expect(Self.render(u, -1) > 0.10)                  // shadows keep detail
        #expect(FilmStock.universal100.layers[0].grainSheets > FilmStock.avenue400.layers[0].grainSheets)
    }
}
