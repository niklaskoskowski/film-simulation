import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A picked photo as a file, preferring the RAW representation (DNG / ProRAW).
struct PickedImageFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .rawImage) { received in
            try PickedImageFile(url: copy(received.file))
        }
        FileRepresentation(importedContentType: .image) { received in
            try PickedImageFile(url: copy(received.file))
        }
    }

    private static func copy(_ source: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Imports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = source.pathExtension.isEmpty ? "jpg" : source.pathExtension
        let dest = dir.appendingPathComponent(UUID().uuidString + "." + ext)
        try FileManager.default.copyItem(at: source, to: dest)
        return dest
    }
}

@MainActor
enum Importer {
    static let fileTypes: [UTType] = [.rawImage, .image, .jpeg, .heic, .png, .tiff]

    @discardableResult
    static func importFile(url: URL, store: FrameStore, settings: AppSettings, stock: FilmStock) throws -> FrameRecord {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let type: SourceType = SourceLoader.isRAW(url: url) ? .importedRAW : .importedJPEG
        return try store.addFrame(copying: url, sourceType: type, stock: stock,
                                  parameters: settings.parameters(for: stock))
    }

    static func importPicked(_ items: [PhotosPickerItem], store: FrameStore, settings: AppSettings,
                             queue: DevelopmentQueue, stock: FilmStock) async -> Int {
        var count = 0
        for item in items {
            if let file = try? await item.loadTransferable(type: PickedImageFile.self) {
                if (try? importFile(url: file.url, store: store, settings: settings, stock: stock)) != nil {
                    count += 1
                }
                try? FileManager.default.removeItem(at: file.url)
            }
        }
        queue.poke()
        return count
    }
}
