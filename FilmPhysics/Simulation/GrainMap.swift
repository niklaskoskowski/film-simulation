import Foundation
import simd

/// Total exposure (after halation) saved by the developer for the microscope.
/// Crystals are regenerated deterministically from seed + parameters and
/// tested against this exposure map, so nothing but the map needs storing.
struct GrainMap: Sendable {
    let width: Int
    let height: Int
    let micrometersPerPixel: Float
    private let data: [Float16]

    var filmSize: SIMD2<Float> {
        SIMD2(Float(width), Float(height)) * micrometersPerPixel
    }

    init?(url: URL) {
        guard let raw = try? Data(contentsOf: url), raw.count > 20 else { return nil }
        let header = raw.withUnsafeBytes { ptr -> (UInt32, UInt32, UInt32, UInt32, Float) in
            (ptr.loadUnaligned(fromByteOffset: 0, as: UInt32.self),
             ptr.loadUnaligned(fromByteOffset: 4, as: UInt32.self),
             ptr.loadUnaligned(fromByteOffset: 8, as: UInt32.self),
             ptr.loadUnaligned(fromByteOffset: 12, as: UInt32.self),
             ptr.loadUnaligned(fromByteOffset: 16, as: Float.self))
        }
        guard header.0 == 0x4650_4744, header.1 == 1 else { return nil }
        width = Int(header.2)
        height = Int(header.3)
        micrometersPerPixel = header.4
        let count = width * height * 4
        guard raw.count >= 20 + count * 2 else { return nil }
        var px = [Float16](repeating: 0, count: count)
        px.withUnsafeMutableBytes { dst in
            raw.withUnsafeBytes { src in
                dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: src[20..<(20 + count * 2)]))
            }
        }
        data = px
    }

    /// Bilinear exposure lookup at a film position in µm.
    func exposure(at p: SIMD2<Float>) -> SIMD3<Float> {
        let x = p.x / micrometersPerPixel - 0.5
        let y = p.y / micrometersPerPixel - 0.5
        let x0 = max(0, min(width - 1, Int(floor(x)))), y0 = max(0, min(height - 1, Int(floor(y))))
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let fx = max(0, min(1, x - Float(x0))), fy = max(0, min(1, y - Float(y0)))
        func px(_ xx: Int, _ yy: Int) -> SIMD3<Float> {
            let i = (yy * width + xx) * 4
            return SIMD3(Float(data[i]), Float(data[i + 1]), Float(data[i + 2]))
        }
        let a = px(x0, y0) * (1 - fx) + px(x1, y0) * fx
        let b = px(x0, y1) * (1 - fx) + px(x1, y1) * fx
        return a * (1 - fy) + b * fy
    }

    func logExposure(at p: SIMD2<Float>, channel: Int) -> Float {
        log10(max(exposure(at: p)[channel], 1e-6))
    }
}
