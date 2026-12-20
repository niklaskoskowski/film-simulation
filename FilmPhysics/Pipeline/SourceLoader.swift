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
    /// - Parameters:
    ///   - lightAdaptation: 0 = the film sees the real light (fixed daylight decode, as film does:
    ///     shade turns blue, tungsten orange). 1 = a correction filter on the lens that fully matches
    ///     the light measured by the camera to the film's balance. In between = a partial filter.
    ///   - filmKelvin: colour temperature the film is balanced for.
    ///   - cropZoom: centre crop of the source (> 1 for frames shot with digital zoom in Bayer RAW,
    ///     which iOS only records unzoomed).
    static func linearImage(url: URL, maxLongEdge: Int, lightAdaptation: Float = 0, filmKelvin: Float = 5500,
                            cropZoom: Float = 1) throws -> CIImage {
        let zoom = CGFloat(max(1, cropZoom))
        var image: CIImage?
        if isRAW(url: url), let raw = CIRAWFilter(imageURL: url) {
            // Keep the decode as close to sensor-linear as Core Image allows:
            // no boost (tone curve), no local tone mapping.
            let asShotK = raw.neutralTemperature, asShotTint = raw.neutralTint
            raw.boostAmount = 0
            raw.localToneMapAmount = 0
            raw.isGamutMappingEnabled = false
            // Sensor noise is not film: remove it before the emulsion is exposed. Bayer RAW
            // skips Apple's processing, so at high ISO its colour noise would otherwise expose
            // the crystals as coloured speckle. The film then adds its own grain.
            if raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = 1 }
            if raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = 0.5 }
            let wb = decodeBalance(asShotKelvin: asShotK, asShotTint: asShotTint,
                                   adaptation: lightAdaptation, filmKelvin: filmKelvin)
            raw.neutralTemperature = wb.kelvin
            raw.neutralTint = wb.tint
            let native = raw.nativeSize
            let longEdge = max(native.width, native.height) / zoom
            if longEdge > CGFloat(maxLongEdge) {
                raw.scaleFactor = Float(CGFloat(maxLongEdge) / longEdge)
            }
            image = raw.outputImage
        } else if let ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
            image = ci
        }
        guard var img = image else { throw SourceLoaderError.unreadable(url.lastPathComponent) }
        if zoom > 1.001 {
            let e = img.extent
            let w = e.width / zoom, h = e.height / zoom
            img = img.cropped(to: CGRect(x: e.midX - w / 2, y: e.midY - h / 2, width: w, height: h))
        }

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

    /// Neutral point for the RAW decode, in mireds (filters add in mireds):
    /// daylight decode + a fraction of the filter that maps the measured light onto the film's balance.
    static func decodeBalance(asShotKelvin: Float, asShotTint: Float, adaptation: Float, filmKelvin: Float)
        -> (kelvin: Float, tint: Float) {
        let a = max(0, min(1, adaptation))
        guard asShotKelvin.isFinite, asShotKelvin > 1000 else { return (5500, 0) }
        let mired = { (k: Float) in 1_000_000 / k }
        let m = mired(5500) + a * (mired(min(max(asShotKelvin, 1800), 20000)) - mired(filmKelvin))
        let kelvin = 1_000_000 / max(m, 20)
        let tint = asShotTint.isFinite ? a * asShotTint : 0
        return (min(max(kelvin, 1800), 50000), tint)
    }

    /// Detects sensor data that came out scrambled (a column/line pattern instead of an image),
    /// as a RAW captured while a lens was still starting up can be. A real scene has similar
    /// detail horizontally and vertically; the broken files are stripes in one direction only.
    static func looksCorrupt(rawData: Data) -> Bool {
        guard let raw = CIRAWFilter(imageData: rawData, identifierHint: "com.adobe.raw-image") else { return true }
        let native = raw.nativeSize
        // Fine enough to keep the stripes (they average out at small sizes): measured ratio
        // ≈ 11 for a broken tele RAW, ≈ 1.1 for real scenes at this size.
        raw.scaleFactor = Float(min(1, 1024 / max(native.width, native.height, 1)))
        guard let img = raw.outputImage else { return true }
        let w = Int(img.extent.width), h = Int(img.extent.height)
        guard w > 8, h > 8 else { return false }
        var px = [Float](repeating: 0, count: w * h * 4)
        let ctx = CIContext(options: [.cacheIntermediates: false])
        px.withUnsafeMutableBytes { p in
            ctx.render(img, toBitmap: p.baseAddress!, rowBytes: w * 16, bounds: img.extent, format: .RGBAf,
                       colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        }
        func lum(_ x: Int, _ y: Int) -> Float {
            let i = (y * w + x) * 4
            return log(0.001 + max(0, 0.3 * px[i] + 0.6 * px[i + 1] + 0.1 * px[i + 2]))
        }
        var dx: Float = 0, dy: Float = 0
        for y in 1..<h - 1 {
            for x in 1..<w - 1 {
                dx += abs(lum(x + 1, y) - lum(x, y))
                dy += abs(lum(x, y + 1) - lum(x, y))
            }
        }
        let ratio = max(dx, dy) / max(min(dx, dy), 1e-3)
        return ratio > 3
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
