import Foundation
import Observation

enum RawCaptureMode: String, CaseIterable, Identifiable, Sendable {
    case bayer
    case proRAW
    case proRAWMax

    var id: String { rawValue }
}

@MainActor
@Observable
final class AppSettings {
    private let d = UserDefaults.standard

    var defaultStockID: String { didSet { d.set(defaultStockID, forKey: "defaultStockID") } }
    /// Selected recipe; nil = the plain film `defaultStockID` with its own defaults.
    var activeRecipeID: UUID? { didSet { d.set(activeRecipeID?.uuidString, forKey: "activeRecipeID") } }
    /// 0 = use the stock's own balance.
    var defaultWhiteBalance: Float { didSet { d.set(defaultWhiteBalance, forKey: "defaultWhiteBalance") } }
    /// Long edge for full development; `fullResolution` (0) = the original's own size.
    var workingLongEdge: Int { didSet { d.set(workingLongEdge, forKey: "workingLongEdgeV2") } }
    var previewFirst: Bool { didSet { d.set(previewFirst, forKey: "previewFirst") } }
    var rawMode: RawCaptureMode { didSet { d.set(rawMode.rawValue, forKey: "rawMode") } }
    /// What this device's camera really delivers; nil until the camera ran once.
    var capabilities: CaptureCapabilities? {
        didSet {
            guard capabilities != oldValue else { return }
            d.set(capabilities.flatMap { try? JSONEncoder().encode($0) }, forKey: "captureCapabilities")
        }
    }
    var showGrid: Bool { didSet { d.set(showGrid, forKey: "showGrid") } }
    var pauseWhenHot: Bool { didSet { d.set(pauseWhenHot, forKey: "pauseWhenHot") } }

    static let fastLongEdge = 1600
    static let fullResolution = 0
    static let resolutionOptions = [fullResolution, 6048, 4032, 3072, 2048]
    /// Metal's texture limit; "full resolution" means no downscaling below this.
    static let maxTextureEdge = 16384

    /// Long edge passed to the developer.
    var developLongEdge: Int { workingLongEdge == Self.fullResolution ? Self.maxTextureEdge : workingLongEdge }
    /// Long edge assumed for time estimates: this camera's own size when developing in full.
    var estimateLongEdge: Int {
        let camera = capabilities?.longEdge(rawMode) ?? 4032
        return workingLongEdge == Self.fullResolution ? camera : min(camera, workingLongEdge)
    }

    static func resolutionLabel(_ edge: Int) -> String {
        edge == fullResolution ? "Original size (no downscaling)" : "\(edge) px long edge"
    }

    init() {
        // One-time move to the new everyday default film (the slide film was the old default).
        var stockID = d.string(forKey: "defaultStockID") ?? FilmStock.universal100.id
        if !d.bool(forKey: "migratedDefaultToAvenue") {
            d.set(true, forKey: "migratedDefaultToAvenue")
            if stockID == FilmStock.meridian100R.id {
                stockID = FilmStock.avenue400.id
                d.set(stockID, forKey: "defaultStockID")
            }
        }
        defaultStockID = stockID
        activeRecipeID = d.string(forKey: "activeRecipeID").flatMap(UUID.init(uuidString:))
        defaultWhiteBalance = d.object(forKey: "defaultWhiteBalance") as? Float ?? 0
        workingLongEdge = d.object(forKey: "workingLongEdgeV2") as? Int ?? Self.fullResolution
        previewFirst = d.object(forKey: "previewFirst") as? Bool ?? true
        rawMode = RawCaptureMode(rawValue: d.string(forKey: "rawMode") ?? "") ?? .proRAWMax
        capabilities = d.data(forKey: "captureCapabilities").flatMap { try? JSONDecoder().decode(CaptureCapabilities.self, from: $0) }
        showGrid = d.object(forKey: "showGrid") as? Bool ?? true
        pauseWhenHot = d.object(forKey: "pauseWhenHot") as? Bool ?? true
    }

    var defaultStock: FilmStock { FilmStock.stock(id: defaultStockID) }

    /// One-time switch to the Universal profile as the standard look: its film becomes the
    /// default film and its recipe (C1) the active one.
    func adoptUniversalDefault(_ recipes: RecipeStore) {
        let flag = "defaultUniversalV1"
        guard !d.bool(forKey: flag) else { return }
        d.set(true, forKey: flag)
        defaultStockID = FilmStock.universal100.id
        if let r = recipes.recipes.first(where: { $0.parameters.filmStockID == FilmStock.universal100.id }) {
            activeRecipeID = r.id
        }
    }

    func parameters(for stock: FilmStock) -> DevelopmentParameters {
        var p = DevelopmentParameters.defaults(for: stock)
        if defaultWhiteBalance > 0, stock.type == .color { p.scan.whiteBalanceKelvin = defaultWhiteBalance }
        return p
    }

    /// What a new frame gets: the active recipe (with a fresh crystal field) or the plain film.
    func currentLook(_ recipes: RecipeStore) -> Look {
        if let r = recipes.recipe(activeRecipeID) {
            return Look(stock: r.stock, parameters: r.parameters.reseeded(), recipeName: r.name)
        }
        return Look(stock: defaultStock, parameters: parameters(for: defaultStock), recipeName: nil)
    }

    func selectFilm(_ stock: FilmStock) {
        defaultStockID = stock.id
        activeRecipeID = nil
    }
}
