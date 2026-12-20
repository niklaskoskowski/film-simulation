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
}

/// AVFoundation wrapper. All session work happens on `sessionQueue`.
final class CameraService: NSObject, @unchecked Sendable {
    enum Availability: Sendable { case unknown, unauthorized, unavailable, ready }

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var pending: [Int64: (CapturedPhoto?) -> Void] = [:]
    private let pendingLock = NSLock()

    private(set) var rawFormat: OSType?
    private(set) var isProRAW = false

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
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input), session.canAddOutput(photoOutput) else {
            return (.unavailable, "")
        }
        self.device = device
        session.inputs.forEach { session.removeInput($0) }
        session.addInput(input)
        if !session.outputs.contains(photoOutput) { session.addOutput(photoOutput) }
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
                             lensPosition: d.lensPosition)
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

    func capture(completion: @escaping @Sendable (CapturedPhoto?) -> Void) {
        sessionQueue.async {
            let settings: AVCapturePhotoSettings
            if let raw = self.rawFormat {
                settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
                if self.isProRAW { settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions }
            } else if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                settings.photoQualityPrioritization = .quality
            } else {
                settings = AVCapturePhotoSettings()
            }
            settings.flashMode = .off
            self.pendingLock.withLock { self.pending[settings.uniqueID] = completion }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }
}

extension CameraService: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        let completion = pendingLock.withLock { pending.removeValue(forKey: id) }
        guard error == nil, let data = photo.fileDataRepresentation() else {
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
