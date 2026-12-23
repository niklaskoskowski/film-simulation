import Foundation

/// What the camera of this device really delivers, read from AVFoundation when the camera
/// starts. Nothing here is assumed from a model name.
struct CaptureCapabilities: Codable, Equatable, Sendable {
    var proRAW: Bool
    var bayer: Bool
    /// Largest still of the main camera and its binned / standard still, in pixels.
    var maxWidth: Int
    var maxHeight: Int
    var standardWidth: Int
    var standardHeight: Int

    /// Whole megapixels as cameras are named (48.8 → 48, 12.2 → 12).
    static func megapixels(_ w: Int, _ h: Int) -> Int { Int((Double(w) * Double(h) / 1_000_000 + 0.05).rounded(.down)) }
    var maxMP: Int { Self.megapixels(maxWidth, maxHeight) }
    var standardMP: Int { Self.megapixels(standardWidth, standardHeight) }
    /// Long edge of a frame shot in `mode`.
    func longEdge(_ mode: RawCaptureMode) -> Int {
        effective(mode) == .proRAWMax ? max(maxWidth, maxHeight) : max(standardWidth, standardHeight)
    }

    /// Capture modes that differ on this device; empty if it has no RAW at all.
    var modes: [RawCaptureMode] {
        var m: [RawCaptureMode] = []
        if bayer { m.append(.bayer) }
        if proRAW { m.append(.proRAW) }
        if proRAW, maxMP > standardMP { m.append(.proRAWMax) }
        return m
    }

    /// The mode actually used when `wanted` is set.
    func effective(_ wanted: RawCaptureMode) -> RawCaptureMode {
        if modes.contains(wanted) { return wanted }
        if wanted == .proRAWMax, proRAW { return .proRAW }
        return modes.last ?? wanted
    }

    func label(_ mode: RawCaptureMode) -> String {
        switch mode {
        case .bayer: "Bayer RAW \(standardMP) MP"
        case .proRAW: "Apple ProRAW \(standardMP) MP"
        case .proRAWMax: "Apple ProRAW Max \(maxMP) MP"
        }
    }

    var explanation: String {
        if modes.isEmpty { return "This camera delivers no RAW. Photos are captured as HEIF with \(standardMP) MP; imported RAW files work in full." }
        if !proRAW { return "This camera delivers Bayer RAW with \(standardMP) MP: the plain sensor data, without digital zoom. Apple ProRAW is not available on this device." }
        var t = ""
        if modes.contains(.proRAWMax) { t = "ProRAW Max captures the full \(maxMP) MP of the sensor. A \(maxMP) MP frame takes about \(max(2, Int((Double(maxMP) / Double(max(1, standardMP))).rounded())))× as long to develop as \(standardMP) MP. " }
        if bayer { t += "Bayer RAW bypasses more of Apple's processing, is limited to \(standardMP) MP and uses the native lenses only." }
        return t
    }
}
