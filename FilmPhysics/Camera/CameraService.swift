@preconcurrency import AVFoundation
import Foundation
import UIKit

struct CapturedPhoto: Sendable {
    var data: Data
    var isRAW: Bool
    var fileExtension: String
}

struct CameraReadout: Sendable, Equatable {
    var iso: Float = 0
    var exposureSeconds: Double = 0
    var bias: Float = 0
    var minISO: Float = 50
    var maxISO: Float = 3200
    var minExposure: Double = 1.0 / 8000
    var maxExposure: Double = 1.0 / 4
    var minBias: Float = -3
    var maxBias: Float = 3
    var lensPosition: Float = 0
    var zoom: Float = 1
}

/// A physical camera behind the lens stops: its 35 mm-equivalent focal length at its own stop.
struct LensInfo: Sendable, Equatable {
    var stop: Float
    var focal: Float
    var name: String
    var megapixels: Int

    /// Full-frame equivalent focal length when the finder shows `zoom` on this camera.
    func focal(atZoom zoom: Float) -> Float { focal * zoom / max(stop, 0.01) }
    /// Digital crop on this camera's sensor at `zoom` (1 = full sensor).
    func crop(atZoom zoom: Float) -> Float { zoom / max(stop, 0.01) }
}

/// AVFoundation wrapper. All session work happens on `sessionQueue`.
final class CameraService: NSObject, @unchecked Sendable {
    /// `busy`: the camera exists but could not be opened right now (in use, interrupted).
    enum Availability: Sendable { case unknown, unauthorized, unavailable, busy, ready }

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var pending: [Int64: (CapturedPhoto?) -> Void] = [:]
    private let pendingLock = NSLock()

    private(set) var rawFormat: OSType?
    private(set) var isProRAW = false
    /// Lens stops in the familiar "0.5× / 1× / 2× / 5×" scale.
    private(set) var lensStops: [Float] = [1]
    /// device.videoZoomFactor × multiplier = displayed zoom (the ultra-wide is factor 1 = 0.5×).
    private(set) var zoomMultiplier: Float = 1
    /// Bayer RAW works only per physical camera: lenses are switched by swapping the input.
    private var rawMode: RawCaptureMode = .proRAWMax
    private var physicalLenses: [(stop: Float, device: AVCaptureDevice)] = []
    private var physicalStop: Float = 1
    /// A camera that was just switched to needs a moment before its RAW data is valid.
    private var lensSwitchedAt = Date.distantPast

    /// The physical cameras of the current setup, sorted by stop.
    private(set) var lenses: [LensInfo] = []

    /// The camera that serves `zoom`: the longest one whose own stop is not beyond it.
    func lens(forZoom zoom: Float) -> LensInfo? {
        lenses.last { $0.stop <= zoom + 0.02 } ?? lenses.first
    }

    /// 35 mm-equivalent focal length from the horizontal field of view of a 4:3 sensor,
    /// matched by the diagonal (43.3 mm), snapped to the value Apple quotes when close.
    static func equivalentFocal(_ d: AVCaptureDevice) -> Float {
        let h = d.activeFormat.videoFieldOfView * .pi / 180
        guard h > 0.05 else { return 0 }
        let raw = 17.3 / tan(h / 2)
        let quoted: [Float] = [13, 24, 26, 28, 48, 52, 77, 100, 120]
        if let k = quoted.min(by: { abs($0 - raw) < abs($1 - raw) }), abs(k - raw) / raw < 0.15 { return k }
        return raw.rounded()
    }

    static func lensInfo(_ d: AVCaptureDevice, stop: Float) -> LensInfo {
        let name: String = switch d.deviceType {
        case .builtInUltraWideCamera: "Ultra Wide"
        case .builtInTelephotoCamera: "Tele"
        default: "Main"
        }
        let mp = largestStill(d).map { CaptureCapabilities.megapixels(Int($0.width), Int($0.height)) } ?? 0
        return LensInfo(stop: stop, focal: equivalentFocal(d), name: name, megapixels: mp)
    }

    static func largestStill(_ d: AVCaptureDevice) -> CMVideoDimensions? {
        d.formats.flatMap(\.supportedMaxPhotoDimensions).max { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
    }

    /// The standard (binned) still: the largest one up to 13 MP.
    static func standardStill(_ dims: [CMVideoDimensions]) -> CMVideoDimensions? {
        let sorted = dims.sorted { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
        return sorted.last { Int($0.width) * Int($0.height) <= 13_000_000 } ?? sorted.first
    }

    /// Any format of this camera delivers ≥ 40 MP stills (then the Camera app offers a 2× crop).
    static func has48MP(_ d: AVCaptureDevice) -> Bool {
        largestStill(d).map { Int($0.width) * Int($0.height) >= 40_000_000 } ?? false
    }

    /// Physical back cameras with their zoom relative to the main camera, from the field of view.
    static func discoverPhysicalLenses() -> [(stop: Float, device: AVCaptureDevice)] {
        let devs = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video, position: .back).devices
        guard let wide = devs.first(where: { $0.deviceType == .builtInWideAngleCamera }) else {
            return devs.prefix(1).map { (1, $0) }
        }
        func halfTan(_ d: AVCaptureDevice) -> Float { tan(d.activeFormat.videoFieldOfView * .pi / 360) }
        return devs.map { d in
            if d == wide { return (Float(1), d) }
            let r = halfTan(wide) / max(halfTan(d), 1e-3)
            // Half-stop names like the Camera app (the measured FOV ratio of the ultra-wide is ≈0.6).
            let stop = max(0.5, (r * 2).rounded() / 2)
            return (stop, d)
        }
        .sorted { $0.stop < $1.stop }
    }

    // MARK: Setup

    func configure(rawMode: RawCaptureMode) async -> (Availability, String) {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            if !granted { return (.unauthorized, "") }
        } else if status != .authorized {
            return (.unauthorized, "")
        }
        return await withCheckedContinuation { c in
            sessionQueue.async {
                c.resume(returning: self.configureForDevice(rawMode: rawMode))
            }
        }
    }

    /// What this device's camera delivers; nil until it was configured once.
    private(set) var capabilities: CaptureCapabilities?
    /// Native lenses only, no digital zoom: always the case when Bayer RAW is really in use.
    var nativeLensesOnly: Bool { rawMode == .bayer }

    /// Sets up the wanted mode, or what comes closest on this device. Without ProRAW the
    /// session must run in real Bayer mode (one physical camera, zoom 1): Bayer RAW with
    /// digital zoom makes capturePhoto throw.
    private func configureForDevice(rawMode wanted: RawCaptureMode) -> (Availability, String) {
        var result = configureSession(rawMode: wanted)
        guard result.0 == .ready else { return result }
        var proRAW = capabilities?.proRAW ?? photoOutput.isAppleProRAWSupported
        if wanted == .bayer, capabilities == nil, !proRAW {
            // A single camera may not report ProRAW: ask the normal setup once before saying no.
            if configureSession(rawMode: .proRAW).0 == .ready { proRAW = photoOutput.isAppleProRAWSupported }
            result = configureSession(rawMode: .bayer)
            guard result.0 == .ready else { return result }
        }
        if wanted != .bayer, !proRAW {
            result = configureSession(rawMode: .bayer)
            // No RAW at all: back to the normal camera with all lenses, as HEIF.
            if result.0 == .ready, rawFormat == nil { result = configureSession(rawMode: .proRAW) }
            guard result.0 == .ready else { return result }
        }
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera]
        if let main = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back).devices.first ?? device,
           let big = Self.largestStill(main),
           let std = Self.standardStill(main.formats.flatMap(\.supportedMaxPhotoDimensions).filter { Int($0.width) * Int($0.height) >= 7_000_000 }) {
            // On ProRAW devices every physical back camera also delivers Bayer RAW.
            capabilities = CaptureCapabilities(proRAW: proRAW, bayer: proRAW || (rawFormat != nil && !isProRAW),
                                               maxWidth: Int(big.width), maxHeight: Int(big.height),
                                               standardWidth: Int(std.width), standardHeight: Int(std.height))
        }
        return result
    }

    private func configureSession(rawMode: RawCaptureMode) -> (Availability, String) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        // A virtual multi-camera device switches lenses by zoom factor (ultra-wide, wide, tele).
        // Bayer RAW needs a single physical camera: there each lens is its own device.
        self.rawMode = rawMode
        let device: AVCaptureDevice
        if rawMode == .bayer {
            physicalLenses = Self.discoverPhysicalLenses()
            guard let chosen = physicalLenses.first(where: { $0.stop == physicalStop })
                    ?? physicalLenses.first(where: { $0.stop == 1 }) ?? physicalLenses.first else {
                return (.unavailable, "")
            }
            physicalStop = chosen.stop
            device = chosen.device
        } else {
            let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back).devices
            guard let d = types.lazy.compactMap({ t in found.first { $0.deviceType == t } }).first else {
                return (.unavailable, "")  // really no back camera (simulator)
            }
            device = d
        }
        // Re-configuring must reuse what is already attached: a second
        // canAddOutput(photoOutput) is false once it is in the session, which used
        // to end in a wrong "no camera" screen.
        let attached = session.inputs.compactMap { $0 as? AVCaptureDeviceInput }.contains { $0.device == device }
        if !attached {
            session.inputs.forEach { session.removeInput($0) }
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                return (.busy, "")
            }
            session.addInput(input)
        }
        if !session.outputs.contains(photoOutput) {
            guard session.canAddOutput(photoOutput) else { return (.busy, "") }
            session.addOutput(photoOutput)
        }
        self.device = device
        photoOutput.maxPhotoQualityPrioritization = .quality

        let wantsProRAW = rawMode != .bayer
        if wantsProRAW, photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = true
        } else {
            photoOutput.isAppleProRAWEnabled = false
        }
        // Only ProRAW Max asks for the largest still the sensor delivers; Bayer RAW and
        // standard ProRAW use the binned readout.
        let dims = device.activeFormat.supportedMaxPhotoDimensions.sorted { $0.width * $0.height < $1.width * $1.height }
        if let target = rawMode == .proRAWMax ? dims.last : Self.standardStill(dims) {
            photoOutput.maxPhotoDimensions = target
        }
        let formats = photoOutput.availableRawPhotoPixelFormatTypes
        if photoOutput.isAppleProRAWEnabled {
            rawFormat = formats.first { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
            isProRAW = rawFormat != nil
        } else {
            rawFormat = formats.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
            isProRAW = false
        }
        configureLenses(device)
        installSystemControls(device: device)
        let label: String
        if rawFormat == nil {
            label = "HEIF · NO RAW"
        } else {
            let md = photoOutput.maxPhotoDimensions
            let mp = CaptureCapabilities.megapixels(Int(md.width), Int(md.height))
            label = isProRAW ? "PRORAW \(mp) MP" : "BAYER RAW \(mp) MP"
        }
        return (.ready, label)
    }

    private func configureLenses(_ d: AVCaptureDevice) {
        if rawMode == .bayer {
            configurePhysicalLenses(d)
            return
        }
        let switchOvers = d.virtualDeviceSwitchOverVideoZoomFactors.map { Float(truncating: $0) }
        let hasUltraWide = d.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        zoomMultiplier = hasUltraWide ? 1 / (switchOvers.first ?? 2) : 1
        let maxFactor = Float(min(d.maxAvailableVideoZoomFactor, 30))
        var stops = [Float(d.minAvailableVideoZoomFactor)] + switchOvers
        stops = stops.map { ($0 * zoomMultiplier * 10).rounded() / 10 }
        // 2× from the centre of a 48 MP main sensor, as the Camera app offers it.
        let main48 = Self.has48MP(d.constituentDevices.first { $0.deviceType == .builtInWideAngleCamera } ?? d)
        if main48, !stops.contains(2), 2 / zoomMultiplier <= maxFactor { stops.append(2) }
        // A 48 MP telephoto also gets its centre crop (e.g. 4× → 8×), like the Camera app.
        if let tele = d.constituentDevices.first(where: { $0.deviceType == .builtInTelephotoCamera }),
           let teleStop = switchOvers.last.map({ ($0 * zoomMultiplier * 10).rounded() / 10 }),
           Self.has48MP(tele) {
            let crop = teleStop * 2
            if crop / zoomMultiplier <= maxFactor { stops.append(crop) }
        }
        // The physical cameras behind the virtual one, each at its own stop.
        let uwStop = (Float(d.minAvailableVideoZoomFactor) * zoomMultiplier * 10).rounded() / 10
        lenses = d.constituentDevices.compactMap { c -> LensInfo? in
            switch c.deviceType {
            case .builtInUltraWideCamera: Self.lensInfo(c, stop: uwStop)
            case .builtInWideAngleCamera: Self.lensInfo(c, stop: 1)
            case .builtInTelephotoCamera:
                switchOvers.last.map { Self.lensInfo(c, stop: ($0 * zoomMultiplier * 10).rounded() / 10) }
            default: nil
            }
        }.sorted { $0.stop < $1.stop }
        if lenses.isEmpty { lenses = [Self.lensInfo(d, stop: 1)] }
        // Classic street focal lengths from the 48 MP main sensor: 28 and 35 mm.
        if let main = lenses.first(where: { $0.stop == 1 }), main.focal > 0, main48 {
            for f: Float in [28, 35] {
                let z = f / main.focal
                if z > 1.05, z / zoomMultiplier <= maxFactor { stops.append((z * 1000).rounded() / 1000) }
            }
        }
        lensStops = Array(Set(stops)).filter { $0 / zoomMultiplier <= maxFactor + 0.01 }.sorted()
        #if DEBUG
        print("FilmPhysics lenses:", d.deviceType.rawValue, "constituents:", d.constituentDevices.map(\.deviceType.rawValue),
              "switchOvers:", switchOvers, "mult:", zoomMultiplier, "maxFactor:", maxFactor, "stops:", lensStops)
        #endif
        if (try? d.lockForConfiguration()) != nil {
            d.videoZoomFactor = CGFloat(max(Float(d.minAvailableVideoZoomFactor), 1 / zoomMultiplier))
            d.unlockForConfiguration()
        }
    }

    private func configurePhysicalLenses(_ d: AVCaptureDevice) {
        // Native lenses only: Bayer RAW is the sensor itself, so no digital crop stops.
        zoomMultiplier = physicalStop
        lensStops = Array(Set(physicalLenses.map(\.stop))).sorted()
        lenses = physicalLenses.map { Self.lensInfo($0.device, stop: $0.stop) }.sorted { $0.stop < $1.stop }
        #if DEBUG
        print("FilmPhysics physical lenses:", physicalLenses.map { ($0.stop, $0.device.deviceType.rawValue) }, "stops:", lensStops)
        #endif
        if (try? d.lockForConfiguration()) != nil {
            d.videoZoomFactor = 1
            d.unlockForConfiguration()
        }
    }

    /// Bayer mode: move the session to another physical camera (on the session queue).
    private func switchPhysicalLens(to lens: (stop: Float, device: AVCaptureDevice)) {
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        if let input = try? AVCaptureDeviceInput(device: lens.device), session.canAddInput(input) {
            session.addInput(input)
            device = lens.device
            lensSwitchedAt = Date()
            physicalStop = lens.stop
            zoomMultiplier = lens.stop
            validateOutput(for: lens.device)
        } else if let old = device, let input = try? AVCaptureDeviceInput(device: old), session.canAddInput(input) {
            session.addInput(input)
        }
        session.commitConfiguration()
        if let d = device {
            installSystemControls(device: d)
            if (try? d.lockForConfiguration()) != nil {
                applyManualFocus(d)
                d.unlockForConfiguration()
            }
        }
    }

    /// Displayed zoom (1 = main lens). Ramps smoothly when `animated`.
    /// In Bayer mode a lens button (`switchLens`) moves to the matching physical camera.
    func setZoom(_ display: Float, animated: Bool, switchLens: Bool = false) {
        if rawMode == .bayer {
            sessionQueue.async {
                if switchLens {
                    let candidates = self.physicalLenses.filter { $0.stop <= display + 0.01 }
                    if let lens = candidates.last ?? self.physicalLenses.first, lens.stop != self.physicalStop {
                        self.switchPhysicalLens(to: lens)
                    }
                }
                guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
                let f = CGFloat(display / self.zoomMultiplier)
                let clamped = min(max(f, d.minAvailableVideoZoomFactor), min(d.maxAvailableVideoZoomFactor, 30))
                if animated { d.ramp(toVideoZoomFactor: clamped, withRate: 12) } else { d.videoZoomFactor = clamped }
                d.unlockForConfiguration()
            }
            return
        }
        let mult = zoomMultiplier
        withDevice { d in
            let f = CGFloat(display / mult)
            let clamped = min(max(f, d.minAvailableVideoZoomFactor), min(d.maxAvailableVideoZoomFactor, 30))
            if animated { d.ramp(toVideoZoomFactor: clamped, withRate: 12) } else { d.videoZoomFactor = clamped }
        }
    }

    /// Camera Control on supported iPhones: exposure bias + zoom (zoom not in Bayer mode,
    /// where only the native lenses are used).
    private func installSystemControls(device: AVCaptureDevice) {
        guard session.supportsControls else { return }
        session.controls.forEach { session.removeControl($0) }
        let bias = AVCaptureSystemExposureBiasSlider(device: device)
        if session.canAddControl(bias) { session.addControl(bias) }
        if rawMode != .bayer {
            let zoom = AVCaptureSystemZoomSlider(device: device)
            if session.canAddControl(zoom) { session.addControl(zoom) }
        }
        session.setControlsDelegate(self, queue: sessionQueue)
    }

    func start() { sessionQueue.async { if !self.session.isRunning { self.session.startRunning() } } }
    func stop() { sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } } }

    // MARK: Readout

    func readout() -> CameraReadout? {
        guard let d = device else { return nil }
        return CameraReadout(iso: d.iso.isFinite ? d.iso : 0,
                             exposureSeconds: d.exposureDuration.isValid && d.exposureDuration.seconds.isFinite ? d.exposureDuration.seconds : 0, bias: d.exposureTargetBias,
                             minISO: d.activeFormat.minISO, maxISO: d.activeFormat.maxISO,
                             minExposure: d.activeFormat.minExposureDuration.seconds,
                             maxExposure: min(d.activeFormat.maxExposureDuration.seconds, 0.5),
                             minBias: d.minExposureTargetBias, maxBias: d.maxExposureTargetBias,
                             lensPosition: d.lensPosition,
                             zoom: Float(d.videoZoomFactor) * zoomMultiplier)
    }

    // MARK: Controls

    private func withDevice(_ body: @escaping @Sendable (AVCaptureDevice) -> Void) {
        sessionQueue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            body(d)
            d.unlockForConfiguration()
        }
    }

    /// Tap/long-press point. With `meterOnly` (manual focus) the focus stays where it was set.
    func focus(at point: CGPoint, lock: Bool, meterOnly: Bool = false) {
        withDevice { d in
            if !meterOnly, d.isFocusPointOfInterestSupported {
                d.focusPointOfInterest = point
                d.focusMode = lock ? .autoFocus : (d.isFocusModeSupported(.continuousAutoFocus) ? .continuousAutoFocus : .autoFocus)
            }
            if d.isExposurePointOfInterestSupported, d.exposureMode != .custom {
                d.exposurePointOfInterest = point
                d.exposureMode = .autoExpose
            }
            if lock {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.withDevice { d in
                        if !meterOnly, d.isFocusModeSupported(.locked) { d.focusMode = .locked }
                        if d.exposureMode != .custom, d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
                    }
                }
            } else if d.exposureMode != .custom {
                d.exposureMode = .continuousAutoExposure
            }
        }
    }

    /// Manual focus: 0 = closest, 1 = farthest the lens reaches.
    var manualFocusSupported: Bool { device?.isLockingFocusWithCustomLensPositionSupported ?? false }

    /// Kept so a lens switch (Bayer mode swaps the camera) keeps the manual focus.
    private var manualFocusPosition: Float?

    func setManualFocus(_ position: Float) {
        withDevice { d in
            self.manualFocusPosition = max(0, min(1, position))
            self.applyManualFocus(d)
        }
    }

    private func applyManualFocus(_ d: AVCaptureDevice) {
        guard let p = manualFocusPosition, d.isLockingFocusWithCustomLensPositionSupported else { return }
        d.setFocusModeLocked(lensPosition: p)
    }

    func setAutoFocus() {
        withDevice { d in
            self.manualFocusPosition = nil
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        }
    }

    func unlock() {
        withDevice { d in
            if self.manualFocusPosition == nil, d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if d.exposureMode != .custom { d.exposureMode = .continuousAutoExposure }
        }
    }

    func setBias(_ bias: Float) {
        withDevice { d in
            d.setExposureTargetBias(max(d.minExposureTargetBias, min(d.maxExposureTargetBias, bias)))
        }
    }

    func setManual(iso: Float, seconds: Double) {
        withDevice { d in
            guard d.isExposureModeSupported(.custom) else { return }
            let isoC = max(d.activeFormat.minISO, min(d.activeFormat.maxISO, iso))
            let lo = d.activeFormat.minExposureDuration.seconds
            let hi = d.activeFormat.maxExposureDuration.seconds
            let t = CMTime(seconds: max(lo, min(hi, seconds)), preferredTimescale: 1_000_000)
            d.setExposureModeCustom(duration: t, iso: isoC)
        }
    }

    func setAuto() {
        withDevice { d in d.exposureMode = .continuousAutoExposure }
    }

    // MARK: Capture

    /// Keeps the photo output consistent with the current camera. Every value must be one
    /// the active format supports, or capturePhoto(with:) throws an Objective-C exception
    /// (that crashed the app after switching lenses in Bayer mode).
    private func validateOutput(for d: AVCaptureDevice) {
        let dims = d.activeFormat.supportedMaxPhotoDimensions.sorted { $0.width * $0.height < $1.width * $1.height }
        let current = photoOutput.maxPhotoDimensions
        if !dims.contains(where: { $0.width == current.width && $0.height == current.height }) {
            let wanted = rawMode == .proRAWMax ? dims.last : Self.standardStill(dims)
            if let wanted { photoOutput.maxPhotoDimensions = wanted }
        }
        let formats = photoOutput.availableRawPhotoPixelFormatTypes
        if let raw = rawFormat, formats.contains(raw) { return }
        if photoOutput.isAppleProRAWEnabled {
            rawFormat = formats.first { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
            isProRAW = rawFormat != nil
        } else {
            rawFormat = formats.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
            isProRAW = false
        }
    }

    /// - Parameter rotationAngle: how the phone is held (0/90/180/270, AVFoundation convention),
    ///   written into the file's orientation so landscape shots come out upright.
    func capture(rotationAngle: CGFloat, completion: @escaping @Sendable (CapturedPhoto?) -> Void) {
        sessionQueue.async {
            if let d = self.device { self.validateOutput(for: d) }
            if let c = self.photoOutput.connection(with: .video), c.isVideoRotationAngleSupported(rotationAngle) {
                c.videoRotationAngle = rotationAngle
            }
            let settings: AVCapturePhotoSettings
            if let raw = self.rawFormat {
                settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
                settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
            } else if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                settings.photoQualityPrioritization = .quality
            } else {
                settings = AVCapturePhotoSettings()
            }
            settings.flashMode = .off
            self.pendingLock.withLock { self.pending[settings.uniqueID] = completion }
            // A camera that was just switched on needs a moment before its RAW data is valid.
            let settle = 1.0 - Date().timeIntervalSince(self.lensSwitchedAt)
            if settle > 0 {
                self.sessionQueue.asyncAfter(deadline: .now() + settle) {
                    self.photoOutput.capturePhoto(with: settings, delegate: self)
                }
            } else {
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }
}

extension CameraService: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        let completion = pendingLock.withLock { pending.removeValue(forKey: id) }
        guard error == nil, let data = photo.fileDataRepresentation() else {
            #if DEBUG
            print("CAPTURE error:", error.map { "\($0)" } ?? "no data", "raw:", photo.isRawPhoto)
            #endif
            completion?(nil)
            return
        }
        let isRAW = photo.isRawPhoto
        completion?(CapturedPhoto(data: data, isRAW: isRAW, fileExtension: isRAW ? "dng" : "heic"))
    }
}

extension CameraService: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}
