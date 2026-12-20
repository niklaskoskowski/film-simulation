import Foundation
import Observation
import UIKit

/// Owns frame metadata (JSON) and the image files inside the app container.
@MainActor
@Observable
final class FrameStore {
    private(set) var frames: [FrameRecord] = []
    var stats = DevelopmentStats()
    private var thumbnailCache: [String: UIImage] = [:]

    let root: URL
    let originals: URL
    let thumbnails: URL
    let developed: URL
    let negatives: URL
    let grainData: URL
    private let framesURL: URL
    private let statsURL: URL

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FilmPhysics", isDirectory: true)
        self.root = base
        originals = base.appendingPathComponent("Originals", isDirectory: true)
        thumbnails = base.appendingPathComponent("Thumbnails", isDirectory: true)
        developed = base.appendingPathComponent("Developed", isDirectory: true)
        negatives = base.appendingPathComponent("Negatives", isDirectory: true)
        grainData = base.appendingPathComponent("GrainData", isDirectory: true)
        framesURL = base.appendingPathComponent("QueueState.json")
        statsURL = base.appendingPathComponent("Stats.json")
        for dir in [base, originals, thumbnails, developed, negatives, grainData] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        load()
    }

    // MARK: Persistence

    private func load() {
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: framesURL),
           let decoded = try? decoder.decode([FrameRecord].self, from: data) {
            frames = decoded
        }
        if let data = try? Data(contentsOf: statsURL),
           let decoded = try? decoder.decode(DevelopmentStats.self, from: data) {
            stats = decoded
        }
        // Anything that was developing when the app died resumes from the queue.
        for i in frames.indices {
            for j in frames[i].versions.indices where frames[i].versions[j].status == .developing {
                frames[i].versions[j].status = .queued
                frames[i].versions[j].interruptions += 1
                frames[i].versions[j].progress = 0
            }
        }
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(frames) {
            try? data.write(to: framesURL, options: .atomic)
        }
        if let data = try? encoder.encode(stats) {
            try? data.write(to: statsURL, options: .atomic)
        }
    }

    // MARK: Frames

    func frame(_ id: UUID) -> FrameRecord? { frames.first { $0.id == id } }

    /// Copies the original into the container (unchanged) and queues a first development.
    @discardableResult
    func addFrame(copying source: URL, sourceType: SourceType, stock: FilmStock,
                  parameters: DevelopmentParameters? = nil, fast: Bool = false) throws -> FrameRecord {
        let id = UUID()
        let ext = source.pathExtension.isEmpty ? "jpg" : source.pathExtension.lowercased()
        let originalName = "\(id.uuidString).\(ext)"
        let dest = originals.appendingPathComponent(originalName)
        try FileManager.default.copyItem(at: source, to: dest)
        return try registerFrame(id: id, originalName: originalName, sourceType: sourceType,
                                 stock: stock, parameters: parameters, fast: fast)
    }

    @discardableResult
    func addFrame(data: Data, fileExtension: String, sourceType: SourceType, stock: FilmStock,
                  parameters: DevelopmentParameters? = nil, fast: Bool = false, cropZoom: Float = 1) throws -> FrameRecord {
        let id = UUID()
        let originalName = "\(id.uuidString).\(fileExtension)"
        try data.write(to: originals.appendingPathComponent(originalName), options: .atomic)
        var record = try registerFrame(id: id, originalName: originalName, sourceType: sourceType,
                                       stock: stock, parameters: parameters, fast: fast)
        if cropZoom > 1.001, let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].cropZoom = cropZoom
            record.cropZoom = cropZoom
            save()
        }
        return record
    }

    private func registerFrame(id: UUID, originalName: String, sourceType: SourceType, stock: FilmStock,
                               parameters: DevelopmentParameters?, fast: Bool) throws -> FrameRecord {
        let url = originals.appendingPathComponent(originalName)
        var thumbName: String?
        if let jpeg = SourceLoader.thumbnailJPEG(url: url) {
            let name = "\(id.uuidString).jpg"
            try? jpeg.write(to: thumbnails.appendingPathComponent(name))
            thumbName = name
        }
        let params = parameters ?? .defaults(for: stock)
        let version = DevelopmentVersion(id: UUID(), createdAt: .now, parameters: params, status: .queued, fastDevelop: fast)
        let record = FrameRecord(id: id, createdAt: .now, sourceType: sourceType, originalFileName: originalName,
                                 thumbnailFileName: thumbName, filmStockID: stock.id, versions: [version],
                                 exif: SourceLoader.exif(url: url))
        frames.insert(record, at: 0)
        save()
        return record
    }

    func addVersion(to frameID: UUID, parameters: DevelopmentParameters, fast: Bool = false) {
        guard let i = frames.firstIndex(where: { $0.id == frameID }) else { return }
        frames[i].versions.append(DevelopmentVersion(id: UUID(), createdAt: .now, parameters: parameters,
                                                     status: .queued, fastDevelop: fast))
        frames[i].filmStockID = parameters.filmStockID
        save()
    }

    func updateVersion(frameID: UUID, versionID: UUID, persist: Bool = true, _ body: (inout DevelopmentVersion) -> Void) {
        guard let i = frames.firstIndex(where: { $0.id == frameID }),
              let j = frames[i].versions.firstIndex(where: { $0.id == versionID }) else { return }
        body(&frames[i].versions[j])
        if persist { save() }
    }

    func deleteFrame(_ id: UUID) {
        guard let frame = frame(id) else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: originalURL(frame))
        if let t = frame.thumbnailFileName { try? fm.removeItem(at: thumbnails.appendingPathComponent(t)) }
        for v in frame.versions { removeFiles(of: v) }
        frames.removeAll { $0.id == id }
        save()
    }

    func deleteVersion(frameID: UUID, versionID: UUID) {
        guard let i = frames.firstIndex(where: { $0.id == frameID }),
              let v = frames[i].versions.first(where: { $0.id == versionID }) else { return }
        removeFiles(of: v)
        frames[i].versions.removeAll { $0.id == versionID }
        save()
    }

    /// Removes all developed files but keeps originals (storage management).
    func purgeDevelopedFiles() {
        for i in frames.indices {
            for v in frames[i].versions { removeFiles(of: v) }
            frames[i].versions.removeAll { $0.status == .finished || $0.status == .failed || $0.status == .cancelled }
            if frames[i].versions.isEmpty {
                let stock = frames[i].stock
                frames[i].versions = [DevelopmentVersion(id: UUID(), createdAt: .now,
                                                         parameters: .defaults(for: stock), status: .paused)]
            }
        }
        thumbnailCache.removeAll()
        save()
    }

    private func removeFiles(of v: DevelopmentVersion) {
        let fm = FileManager.default
        if let n = v.outputFileName { try? fm.removeItem(at: developed.appendingPathComponent(n)) }
        if let n = v.negativeFileName { try? fm.removeItem(at: negatives.appendingPathComponent(n)) }
        if let n = v.grainDataFileName { try? fm.removeItem(at: grainData.appendingPathComponent(n)) }
        try? fm.removeItem(at: developedThumbnailURL(v))
        thumbnailCache[v.id.uuidString] = nil
    }

    // MARK: URLs

    func originalURL(_ f: FrameRecord) -> URL { originals.appendingPathComponent(f.originalFileName) }
    func developedURL(_ v: DevelopmentVersion) -> URL? { v.outputFileName.map { developed.appendingPathComponent($0) } }
    func negativeURL(_ v: DevelopmentVersion) -> URL? { v.negativeFileName.map { negatives.appendingPathComponent($0) } }
    func grainDataURL(_ v: DevelopmentVersion) -> URL? { v.grainDataFileName.map { grainData.appendingPathComponent($0) } }
    func developedThumbnailURL(_ v: DevelopmentVersion) -> URL { thumbnails.appendingPathComponent("dev-\(v.id.uuidString).jpg") }

    func thumbnail(for frame: FrameRecord) -> UIImage? {
        if let v = frame.latestFinished {
            let key = v.id.uuidString
            if let img = thumbnailCache[key] { return img }
            if let img = UIImage(contentsOfFile: developedThumbnailURL(v).path) {
                thumbnailCache[key] = img
                return img
            }
        }
        guard let name = frame.thumbnailFileName else { return nil }
        if let img = thumbnailCache[name] { return img }
        let img = UIImage(contentsOfFile: thumbnails.appendingPathComponent(name).path)
        thumbnailCache[name] = img
        return img
    }

    func originalThumbnail(for frame: FrameRecord) -> UIImage? {
        guard let name = frame.thumbnailFileName else { return nil }
        return UIImage(contentsOfFile: thumbnails.appendingPathComponent(name).path)
    }

    func invalidateThumbnail(_ versionID: UUID) { thumbnailCache[versionID.uuidString] = nil }

    var storageBytes: Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    var freeBytes: Int64 {
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? .max
    }
}
