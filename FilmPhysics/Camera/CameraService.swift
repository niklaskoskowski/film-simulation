@preconcurrency import AVFoundation
import Foundation
import UIKit

struct CapturedPhoto: Sendable {
    var data: Data
    var isRAW: Bool
    var fileExtension: String
    /// Digital zoom that was active; the file itself is unzoomed (Bayer RAW requires zoom 1.0).
    var cropZoom: Float = 1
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

/// AVFoundation wrapper. All session work happens on `sessionQueue`.
final class CameraService: NSObject, @unchecked Sendable {
    /// `busy`: the camera exists but could not be opened right now (in use, interrupted).
    enum Availability: Sendable { case unknown, unauthorized, unavailable, busy, ready }

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var pending: [Int64: (completion: (CapturedPhoto?) -> Void, crop: Float)] = [:]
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

    /// Any format of this camera delivers ≥ 40 MP stills (then the Camera app offers a 2× crop).
    static func has48MP(_ d: AVCaptureDevice) -> Bool {
        d.formats.contains { f in f.supportedMaxPhotoDimensions.contains { Int($0.width) * Int($0.height) >= 40_000_000 } }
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
                c.resume(returning: self.configureSession(rawMode: rawMode))
            }
        }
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
        // Largest still the sensor delivers (8064×6048 = 48 MP on the Pro main camera).
        // Only ProRAW Max asks for it; Bayer RAW and ProRAW 12 MP use the binned 12 MP readout.
        let dims = device.activeFormat.supportedMaxPhotoDimensions.sorted { $0.width * $0.height < $1.width * $1.height }
        if let target = rawMode == .proRAWMax ? dims.last : dims.first(where: { $0.width * $0.height >= 11_000_000 }) ?? dims.last {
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
            let mp = Int((Double(md.width) * Double(md.height) / 1_000_000).rounded())
            label = isProRAW ? "PRORAW \(mp) MP" : "BAYER RAW \(min(mp, 12)) MP"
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
        // 2× from the centre of the 48 MP main sensor, as the Camera app offers it.
        if !stops.contains(2), 2 / zoomMultiplier <= maxFactor { stops.append(2) }
        // A 48 MP telephoto also gets its centre crop (e.g. 4× → 8×), like the Camera app.
        if let tele = d.constituentDevices.first(where: { $0.deviceType == .builtInTelephotoCamera }),
           let teleStop = switchOvers.last.map({ ($0 * zoomMultiplier * 10).rounded() / 10 }),
           Self.has48MP(tele) {
            let crop = teleStop * 2
            if crop / zoomMultiplier <= maxFactor { stops.append(crop) }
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
        zoomMultiplier = physicalStop
        var stops = physicalLenses.map(\.stop)
        if !stops.contains(2), stops.contains(1) { stops.append(2) }  // centre crop of the main camera
        if let tele = physicalLenses.last, tele.stop > 2, Self.has48MP(tele.device) {
            stops.append(tele.stop * 2)
        }
        lensStops = Array(Set(stops)).sorted()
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
        if let d = device { installSystemControls(device: d) }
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

    /// Camera Control on supported iPhones: exposure bias + zoom.
    private func installSystemControls(device: AVCaptureDevice) {
        guard session.supportsControls else { return }
        session.controls.forEach { session.removeControl($0) }
        let bias = AVCaptureSystemExposureBiasSlider(device: device)
        if session.canAddControl(bias) { session.addControl(bias) }
        let zoom = AVCaptureSystemZoomSlider(device: device)
        if session.canAddControl(zoom) { session.addControl(zoom) }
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

    func focus(at point: CGPoint, lock: Bool) {
        withDevice { d in
            if d.isFocusPointOfInterestSupported {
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
                        if d.isFocusModeSupported(.locked) { d.focusMode = .locked }
                        if d.exposureMode != .custom, d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
                    }
                }
            } else if d.exposureMode != .custom {
                d.exposureMode = .continuousAutoExposure
            }
        }
    }

    func unlock() {
        withDevice { d in
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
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
            let wanted = rawMode == .proRAWMax ? dims.last : (dims.last { $0.width * $0.height <= 13_000_000 } ?? dims.first)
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
            // iOS refuses Bayer RAW unless videoZoomFactor == 1.0 (it throws and the app crashed).
            // Shoot the full sensor and record the zoom; development crops the centre.
            var crop: Float = 1
            if self.rawFormat != nil, !self.isProRAW, let d = self.device, d.videoZoomFactor != 1,
               (try? d.lockForConfiguration()) != nil {
                crop = Float(d.videoZoomFactor)
                d.cancelVideoZoomRamp()
                d.videoZoomFactor = 1
                d.unlockForConfiguration()
            }
            self.pendingLock.withLock { self.pending[settings.uniqueID] = (completion, crop) }
            // After un-zooming or a lens switch, let the camera settle before capturing.
            let settle = max(crop > 1 ? 0.2 : 0, 1.0 - Date().timeIntervalSince(self.lensSwitchedAt))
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
        let entry = pendingLock.withLock { pending.removeValue(forKey: id) }
        // Back to the framed zoom only once the photo is complete (long tele exposures).
        if let crop = entry?.crop, crop > 1 {
            sessionQueue.async {
                guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
                d.videoZoomFactor = min(CGFloat(crop), d.maxAvailableVideoZoomFactor)
                d.unlockForConfiguration()
            }
        }
        guard error == nil, let data = photo.fileDataRepresentation() else {
            #if DEBUG
            print("CAPTURE error:", error.map { "\($0)" } ?? "no data", "raw:", photo.isRawPhoto)
            #endif
            entry?.completion(nil)
            return
        }
        let isRAW = photo.isRawPhoto
        entry?.completion(CapturedPhoto(data: data, isRAW: isRAW, fileExtension: isRAW ? "dng" : "heic",
                                        cropZoom: isRAW ? entry?.crop ?? 1 : 1))
    }
}

extension CameraService: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}
