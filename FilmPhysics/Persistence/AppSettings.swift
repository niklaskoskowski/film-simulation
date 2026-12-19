import Foundation
import Observation

enum RawCaptureMode: String, CaseIterable, Identifiable, Sendable {
    case bayer
    case proRAW
    case proRAWMax

    var id: String { rawValue }
    var label: String {
        switch self {
        case .bayer: "Bayer RAW (DNG)"
        case .proRAW: "Apple ProRAW 12 MP"
        case .proRAWMax: "Apple ProRAW Max"
        }
    }
}

@MainActor
@Observable
final class AppSettings {
    private let d = UserDefaults.standard

    var defaultStockID: String { didSet { d.set(defaultStockID, forKey: "defaultStockID") } }
    /// 0 = use the stock's own balance.
    var defaultWhiteBalance: Float { didSet { d.set(defaultWhiteBalance, forKey: "defaultWhiteBalance") } }
    var workingLongEdge: Int { didSet { d.set(workingLongEdge, forKey: "workingLongEdge") } }
    var previewFirst: Bool { didSet { d.set(previewFirst, forKey: "previewFirst") } }
    var rawMode: RawCaptureMode { didSet { d.set(rawMode.rawValue, forKey: "rawMode") } }
    var showGrid: Bool { didSet { d.set(showGrid, forKey: "showGrid") } }
    var pauseWhenHot: Bool { didSet { d.set(pauseWhenHot, forKey: "pauseWhenHot") } }

    static let fastLongEdge = 1600
    static let resolutionOptions = [2048, 3072, 4032, 6048]

    init() {
        defaultStockID = d.string(forKey: "defaultStockID") ?? FilmStock.ember640T.id
        defaultWhiteBalance = d.object(forKey: "defaultWhiteBalance") as? Float ?? 0
        workingLongEdge = d.object(forKey: "workingLongEdge") as? Int ?? 4032
        previewFirst = d.object(forKey: "previewFirst") as? Bool ?? true
        rawMode = RawCaptureMode(rawValue: d.string(forKey: "rawMode") ?? "") ?? .bayer
        showGrid = d.object(forKey: "showGrid") as? Bool ?? true
        pauseWhenHot = d.object(forKey: "pauseWhenHot") as? Bool ?? true
    }

    var defaultStock: FilmStock { FilmStock.stock(id: defaultStockID) }

    func parameters(for stock: FilmStock) -> DevelopmentParameters {
        var p = DevelopmentParameters.defaults(for: stock)
        if defaultWhiteBalance > 0, stock.type == .color { p.scan.whiteBalanceKelvin = defaultWhiteBalance }
        return p
    }
}
