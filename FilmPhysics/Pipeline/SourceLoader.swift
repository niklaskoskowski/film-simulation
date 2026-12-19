import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SourceLoaderError: LocalizedError {
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "Could not decode \(name). The original was kept."
        }
    }
}

/// Stage 0: decode RAW/DNG/ProRAW or JPEG/HEIF into linear scene RGB.
enum SourceLoader {
    static func isRAW(url: URL) -> Bool {
        if let type = UTType(filenameExtension: url.pathExtension.lowercased()) {
            return type.conforms(to: .rawImage)
        }
        return false
    }

    /// Returns a linear (extended linear sRGB working space) CIImage, oriented upright,
    /// scaled so its long edge is ≤ `maxLongEdge`.
    static func linearImage(url: URL, maxLongEdge: Int) throws -> CIImage {
        var image: CIImage?
        if isRAW(url: url), let raw = CIRAWFilter(imageURL: url) {
            // Keep the decode as close to sensor-linear as Core Image allows:
            // no boost (tone curve), no local tone mapping, fixed daylight balance
            // so tungsten film renders tungsten light the way film would.
            raw.boostAmount = 0
            raw.localToneMapAmount = 0
            raw.isGamutMappingEnabled = false
            raw.neutralTemperature = 5500
            raw.neutralTint = 0
            let native = raw.nativeSize
            let longEdge = max(native.width, native.height)
            if longEdge > CGFloat(maxLongEdge) {
                raw.scaleFactor = Float(CGFloat(maxLongEdge) / longEdge)
            }
            image = raw.outputImage
        } else if let ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
            image = ci
        }
        guard var img = image else { throw SourceLoaderError.unreadable(url.lastPathComponent) }

        let longEdge = max(img.extent.width, img.extent.height)
        if longEdge > CGFloat(maxLongEdge) + 1 {
            let s = CGFloat(maxLongEdge) / longEdge
            img = img.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: s, kCIInputAspectRatioKey: 1.0,
            ])
        }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.origin.x, y: -img.extent.origin.y))
        // Integral extent for texture rendering.
        let w = floor(img.extent.width), h = floor(img.extent.height)
        return img.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }

    static func nativeLongEdge(url: URL) -> Int? {
        if isRAW(url: url), let raw = CIRAWFilter(imageURL: url) {
            return Int(max(raw.nativeSize.width, raw.nativeSize.height))
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        return max(w, h)
    }

    static func exif(url: URL) -> EXIFSummary? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        var s = EXIFSummary()
        s.cameraModel = tiff[kCGImagePropertyTIFFModel] as? String
        s.lens = exif[kCGImagePropertyExifLensModel] as? String
        s.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Double])?.first
        s.exposureTime = exif[kCGImagePropertyExifExposureTime] as? Double
        s.fNumber = exif[kCGImagePropertyExifFNumber] as? Double
        s.focalLength = exif[kCGImagePropertyExifFocalLength] as? Double
        s.pixelWidth = props[kCGImagePropertyPixelWidth] as? Int
        s.pixelHeight = props[kCGImagePropertyPixelHeight] as? Int
        if isRAW(url: url), let raw = CIRAWFilter(imageURL: url) {
            // ImageIO reports the embedded preview for DNG; use the sensor size.
            s.pixelWidth = Int(raw.nativeSize.width)
            s.pixelHeight = Int(raw.nativeSize.height)
        }
        return s
    }

    /// Fast, display-ready thumbnail (uses embedded previews for RAW).
    static func thumbnailJPEG(url: URL, maxPixel: Int = 600) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
