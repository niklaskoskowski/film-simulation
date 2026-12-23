import Foundation

enum SourceType: String, Codable, Sendable {
    case cameraRAW
    case cameraProcessed
    case importedRAW
    case importedJPEG

    var isRAW: Bool { self == .cameraRAW || self == .importedRAW }

    var label: String {
        switch self {
        case .cameraRAW: "Camera RAW"
        case .cameraProcessed: "Camera HEIF (no RAW)"
        case .importedRAW: "Imported RAW"
        case .importedJPEG: "Imported JPEG/HEIF"
        }
    }
}

enum DevelopmentStatus: String, Codable, Sendable {
    case queued
    case developing
    case paused
    case finished
    case failed
    case cancelled

    var badge: String {
        switch self {
        case .queued: "WAITING"
        case .developing: "DEVELOPING"
        case .paused: "PAUSED"
        case .finished: "DONE"
        case .failed: "ERROR"
        case .cancelled: "CANCELLED"
        }
    }

    var isPending: Bool { self == .queued || self == .developing || self == .paused }
}

enum ThermalLevel: String, Codable, Sendable, CaseIterable {
    case nominal, fair, serious, critical

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .fair
        }
    }

    var label: String { rawValue.capitalized }
    /// 0…1 position of the needle on the temperature instrument.
    var gauge: Double {
        switch self {
        case .nominal: 0.18
        case .fair: 0.45
        case .serious: 0.72
        case .critical: 0.95
        }
    }
}

struct ThermalSample: Codable, Hashable, Sendable {
    var level: ThermalLevel
    var seconds: Double
}

struct DevelopmentParameters: Codable, Hashable, Sendable {
    var filmStockID: String
    /// Push/pull of the in-camera exposure, applied to the emulsion.
    var exposureEV: Float = 0
    var scan: ScanParameters
    /// Multiplies the stock's physical back-reflection (remjet/backing model).
    var halationScale: Float = 1
    /// Emulsion parameter: scales crystal and dye-cloud size (not an overlay strength).
    var grainScale: Float = 1
    /// Strength of the crystal-by-crystal fluctuation (coating thickness). 0 = grainless.
    var grainAmount: Float = 1
    /// Dye-cloud size relative to crystal spacing: soft and smeared vs. crisp dots.
    var cloudSoftness: Float = 1
    /// Width of the crystal size distribution: even vs. clumpy grain.
    var sizeSpread: Float = 1
    /// Film speed of the emulsion (nil = the stock's own ISO). Another speed of the same
    /// film: faster emulsions have bigger crystals and dye clouds and fewer of them.
    var filmISO: Float?
    /// Strength of the development inhibitors: crisper edges, cleaner colour. 1 = natural.
    var edgeEffect: Float = 1
    /// Deterministic seed for the crystal field.
    var seed: UInt32
    /// Push (+) / pull (−) processing in stops. The film is rated at ISO·2^push
    /// (it receives that much less light) and developed longer/shorter.
    var pushStops: Float = 0
    /// Bleach bypass: fraction of developed silver left in the film (0…1).
    var silverRetention: Float = 0
    /// Correction filter driven by the camera's light measurement (0 = film sees the
    /// real light, 1 = fully corrected to the film's balance). See SourceLoader.
    var lightAdaptation: Float = Self.defaultLightAdaptation
    static let defaultLightAdaptation: Float = 0.8

    init(filmStockID: String, exposureEV: Float = 0, scan: ScanParameters, halationScale: Float = 1,
         grainScale: Float = 1, seed: UInt32, pushStops: Float = 0, silverRetention: Float = 0,
         lightAdaptation: Float = DevelopmentParameters.defaultLightAdaptation) {
        self.filmStockID = filmStockID; self.exposureEV = exposureEV; self.scan = scan
        self.halationScale = halationScale; self.grainScale = grainScale; self.seed = seed
        self.pushStops = pushStops; self.silverRetention = silverRetention
        self.lightAdaptation = lightAdaptation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filmStockID = try c.decode(String.self, forKey: .filmStockID)
        exposureEV = try c.decodeIfPresent(Float.self, forKey: .exposureEV) ?? 0
        scan = try c.decodeIfPresent(ScanParameters.self, forKey: .scan) ?? ScanParameters()
        halationScale = try c.decodeIfPresent(Float.self, forKey: .halationScale) ?? 1
        grainScale = try c.decodeIfPresent(Float.self, forKey: .grainScale) ?? 1
        grainAmount = try c.decodeIfPresent(Float.self, forKey: .grainAmount) ?? 1
        cloudSoftness = try c.decodeIfPresent(Float.self, forKey: .cloudSoftness) ?? 1
        sizeSpread = try c.decodeIfPresent(Float.self, forKey: .sizeSpread) ?? 1
        edgeEffect = try c.decodeIfPresent(Float.self, forKey: .edgeEffect) ?? 1
        filmISO = try c.decodeIfPresent(Float.self, forKey: .filmISO)
        seed = try c.decodeIfPresent(UInt32.self, forKey: .seed) ?? 1
        pushStops = try c.decodeIfPresent(Float.self, forKey: .pushStops) ?? 0
        silverRetention = try c.decodeIfPresent(Float.self, forKey: .silverRetention) ?? 0
        // Frames saved before this setting existed keep the fixed daylight decode.
        lightAdaptation = try c.decodeIfPresent(Float.self, forKey: .lightAdaptation) ?? 0
    }

    static func defaults(for stock: FilmStock, seed: UInt32 = .random(in: 1...UInt32.max - 1)) -> DevelopmentParameters {
        DevelopmentParameters(filmStockID: stock.id, scan: stock.scanDefaults, seed: seed)
    }

    /// Same look with a fresh crystal field (a recipe applied to a new frame).
    func reseeded(_ seed: UInt32 = .random(in: 1...UInt32.max - 1)) -> DevelopmentParameters {
        var p = self
        p.seed = seed
        return p
    }
}

struct EXIFSummary: Codable, Hashable, Sendable {
    var cameraModel: String?
    var lens: String?
    var iso: Double?
    var exposureTime: Double?
    var fNumber: Double?
    var focalLength: Double?
    var pixelWidth: Int?
    var pixelHeight: Int?

    var shutterText: String? {
        guard let t = exposureTime, t > 0 else { return nil }
        return t >= 1 ? String(format: "%.1fs", t) : "1/\(Int((1 / t).rounded()))"
    }
}

struct DevelopmentVersion: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var createdAt: Date
    var parameters: DevelopmentParameters
    var outputFileName: String?
    var negativeFileName: String?
    var grainDataFileName: String?
    var durationSeconds: Double?
    var status: DevelopmentStatus
    var errorMessage: String?
    /// True if the job should run at preview resolution only.
    var fastDevelop: Bool = false
    /// Long edge in pixels of the developed image (decides grain scale per pixel).
    var developedLongEdge: Int?
    var micrometersPerPixel: Float?
    var progress: Double = 0
    var interruptions: Int = 0
    var thermalSamples: [ThermalSample] = []

    var stock: FilmStock { FilmStock.stock(id: parameters.filmStockID) }
}

struct FrameRecord: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var createdAt: Date
    var sourceType: SourceType
    var originalFileName: String
    var thumbnailFileName: String?
    var filmStockID: String
    var versions: [DevelopmentVersion]
    var exif: EXIFSummary?
    /// Digital zoom at capture, applied as a centre crop when developing (nil = none).
    var cropZoom: Float? = nil

    var latestVersion: DevelopmentVersion? { versions.last }
    var latestFinished: DevelopmentVersion? { versions.last { $0.status == .finished } }

    var status: DevelopmentStatus {
        if versions.contains(where: { $0.status == .developing }) { return .developing }
        if versions.contains(where: { $0.status == .queued }) { return .queued }
        if versions.contains(where: { $0.status == .paused }) { return .paused }
        return latestVersion?.status ?? .queued
    }

    var thermalSamples: [ThermalSample] { versions.flatMap(\.thermalSamples) }
    var stock: FilmStock { FilmStock.stock(id: filmStockID) }
}

/// One completed, uninterrupted development used for the statistics.
struct DevelopmentRun: Codable, Hashable, Sendable {
    var duration: Double
    var megapixels: Double
    var fractions: [ThermalLevel: Double]
    var date: Date
}

struct DevelopmentStats: Codable, Sendable {
    var attempts: Int = 0
    var completed: Int = 0
    var activeSeconds: Double = 0
    var secondsPerLevel: [ThermalLevel: Double] = [:]
    var runs: [DevelopmentRun] = []

    mutating func record(samples: [ThermalSample]) {
        for s in samples {
            secondsPerLevel[s.level, default: 0] += s.seconds
            activeSeconds += s.seconds
        }
    }

    mutating func addRun(_ run: DevelopmentRun) {
        runs.append(run)
        if runs.count > 300 { runs.removeFirst(runs.count - 300) }
    }

    /// Average full development time per thermal level. Mixed runs are split
    /// proportionally: each run contributes its duration with weight = fraction.
    func averageDuration(for level: ThermalLevel) -> Double? {
        var weighted = 0.0, weights = 0.0
        for run in runs {
            let f = run.fractions[level] ?? 0
            weighted += run.duration * f
            weights += f
        }
        return weights > 0.0001 ? weighted / weights : nil
    }

    /// Seconds per megapixel over recent runs, used for queue estimates.
    var secondsPerMegapixel: Double? {
        let recent = runs.suffix(20).filter { $0.megapixels > 0.1 }
        guard !recent.isEmpty else { return nil }
        return recent.map { $0.duration / $0.megapixels }.reduce(0, +) / Double(recent.count)
    }
}

extension Array where Element == ThermalSample {
    /// Merges consecutive samples into per-level totals.
    func adding(_ level: ThermalLevel, seconds: Double) -> [ThermalSample] {
        var copy = self
        if let i = copy.firstIndex(where: { $0.level == level }) {
            copy[i].seconds += seconds
        } else {
            copy.append(ThermalSample(level: level, seconds: seconds))
        }
        return copy
    }

    var fractions: [ThermalLevel: Double] {
        let total = reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return [:] }
        var out: [ThermalLevel: Double] = [:]
        for s in self { out[s.level, default: 0] += s.seconds / total }
        return out
    }
}
