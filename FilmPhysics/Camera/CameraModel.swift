@preconcurrency import AVFoundation
import CoreMotion
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class CameraModel {
    let service = CameraService()
    private(set) var availability: CameraService.Availability = .unknown
    private(set) var formatLabel = ""
    private(set) var readout = CameraReadout()
    private(set) var isCapturing = false
    private(set) var flash = false
    var focusPoint: CGPoint?
    var locked = false
    var bias: Float = 0 { didSet { service.setBias(bias) } }
    var manual = false {
        didSet {
            if manual { applyManual() } else { service.setAuto() }
        }
    }
    /// Manual focus (MF): the lens stays at `focusPosition`; taps only meter.
    var manualFocus = false {
        didSet {
            guard manualFocus != oldValue else { return }
            if manualFocus {
                focusPosition = readout.lensPosition
                service.setManualFocus(focusPosition)
                focusPoint = nil
            } else {
                service.setAutoFocus()
            }
        }
    }
    /// 0 = closest focus, 1 = farthest (≈ infinity).
    var focusPosition: Float = 1 { didSet { if manualFocus { service.setManualFocus(focusPosition) } } }
    var manualFocusSupported: Bool { service.manualFocusSupported }
    var manualISO: Float = 640
    var manualShutter: Double = 1.0 / 60
    var lastError: String?
    private var pollTask: Task<Void, Never>?
    private var configuredMode: RawCaptureMode?

    // MARK: Orientation
    // Read from gravity, so it works with the UI locked to portrait and with the
    // system rotation lock on. 90 = portrait (AVFoundation's capture angle).
    private(set) var captureAngle: CGFloat = 90
    /// How far small controls turn to stay upright (degrees).
    /// On iPad the whole interface rotates, so the controls must not turn again.
    var uiRotation: Double {
        if UIDevice.current.userInterfaceIdiom == .pad { return 0 }
        return switch captureAngle {
        case 0: 90
        case 180: -90
        case 270: 180
        default: 0
        }
    }
    private let motion = CMMotionManager()

    func startOrientationUpdates() {
        guard motion.isAccelerometerAvailable, !motion.isAccelerometerActive else { return }
        motion.accelerometerUpdateInterval = 0.2
        motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let a = data?.acceleration else { return }
            MainActor.assumeIsolated { self?.updateOrientation(x: a.x, y: a.y, z: a.z) }
        }
    }

    private func updateOrientation(x: Double, y: Double, z: Double) {
        guard abs(z) < 0.85 else { return }          // lying flat: keep the last orientation
        let angle: CGFloat
        if abs(x) > abs(y) + 0.2 {
            angle = x < 0 ? 0 : 180                  // landscape, home side right / left
        } else if abs(y) > abs(x) + 0.2 {
            angle = y < 0 ? 90 : 270                 // portrait / upside down
        } else {
            return                                   // near the diagonal: hysteresis
        }
        if angle != captureAngle { withAnimation(.easeOut(duration: 0.25)) { captureAngle = angle } }
    }

    var hasRAW: Bool { service.rawFormat != nil }

    func configure(rawMode: RawCaptureMode) async {
        guard configuredMode != rawMode || availability != .ready else { return }
        let (a, label) = await service.configure(rawMode: rawMode)
        availability = a
        formatLabel = label
        configuredMode = rawMode
        if a == .ready {
            busyRetries = 0
            service.start()
            startPolling()
        } else if a == .busy, busyRetries < 5 {
            // Usually a short handover from another app or a phone call: try again.
            busyRetries += 1
            configuredMode = nil
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                await configure(rawMode: rawMode)
            }
        }
    }
    private var busyRetries = 0

    func stop() {
        service.stop()
        pollTask?.cancel()
        pollTask = nil
    }

    func resume() {
        if availability == .busy || availability == .unknown {
            // Try again, e.g. after another app released the camera.
            let mode = configuredMode ?? .proRAWMax
            configuredMode = nil
            Task { await configure(rawMode: mode) }
            return
        }
        guard availability == .ready else { return }
        service.start()
        startPolling()
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self, let r = self.service.readout() { self.readout = r }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func applyManual() {
        service.setManual(iso: manualISO, seconds: manualShutter)
    }

    func tap(devicePoint: CGPoint, layerPoint: CGPoint) {
        locked = false
        focusPoint = layerPoint
        service.focus(at: devicePoint, lock: false, meterOnly: manualFocus)
    }

    func longPress(devicePoint: CGPoint, layerPoint: CGPoint) {
        locked = true
        focusPoint = layerPoint
        service.focus(at: devicePoint, lock: true, meterOnly: manualFocus)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: Zoom

    var lensStops: [Float] { service.lensStops }
    /// The physical camera serving the current zoom (name, megapixels, focal length).
    var activeLens: LensInfo? { service.lens(forZoom: readout.zoom) }
    func lens(forZoom z: Float) -> LensInfo? { service.lens(forZoom: z) }
    private var pinchStart: Float?

    func selectLens(_ display: Float) {
        service.setZoom(display, animated: true, switchLens: true)
    }

    /// Bayer RAW: pinching steps between the native lenses instead of zooming digitally.
    var nativeLensesOnly: Bool { service.nativeLensesOnly }
    var capabilities: CaptureCapabilities? { service.capabilities }
    private var pinchScale: CGFloat = 1

    func pinch(_ scale: CGFloat) {
        if nativeLensesOnly { pinchScale = scale; return }
        if pinchStart == nil { pinchStart = readout.zoom }
        let lo = lensStops.first ?? 1, hi = max(10, (lensStops.last ?? 1) * 2)
        let z = min(max((pinchStart ?? 1) * Float(scale), lo), hi)
        service.setZoom(z, animated: false)
    }

    func pinchEnded() {
        pinchStart = nil
        guard nativeLensesOnly else { return }
        let stops = lensStops
        let current = stops.min { abs($0 - readout.zoom) < abs($1 - readout.zoom) } ?? 1
        if let i = stops.firstIndex(of: current) {
            if pinchScale > 1.4, i + 1 < stops.count { selectLens(stops[i + 1]) }
            if pinchScale < 0.7, i > 0 { selectLens(stops[i - 1]) }
        }
        pinchScale = 1
    }

    func unlock() {
        locked = false
        focusPoint = nil
        service.unlock()
    }

    func capture(onPhoto: @escaping @MainActor (CapturedPhoto) -> Void) {
        guard availability == .ready, !isCapturing else { return }
        isCapturing = true
        flash = true
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            self.flash = false
        }
        service.capture(rotationAngle: captureAngle) { photo in
            Task { @MainActor in
                self.isCapturing = false
                if let photo { onPhoto(photo) } else { self.lastError = "Capture failed" }
            }
        }
    }
}

/// UIKit preview with tap / long-press handling.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var onTap: (CGPoint, CGPoint) -> Void
    var onLongPress: (CGPoint, CGPoint) -> Void

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onTap: ((CGPoint, CGPoint) -> Void)?
        var onLongPress: ((CGPoint, CGPoint) -> Void)?

        /// The UI is portrait-only on iPhone; on iPad it rotates, so the preview has to follow.
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let c = previewLayer.connection,
                  let orientation = window?.windowScene?.effectiveGeometry.interfaceOrientation else { return }
            let angle: CGFloat = switch orientation {
            case .landscapeRight: 0
            case .landscapeLeft: 180
            case .portraitUpsideDown: 270
            default: 90
            }
            if c.isVideoRotationAngleSupported(angle), c.videoRotationAngle != angle { c.videoRotationAngle = angle }
        }

        @objc func handleTap(_ g: UITapGestureRecognizer) {
            let p = g.location(in: self)
            onTap?(previewLayer.captureDevicePointConverted(fromLayerPoint: p), p)
        }

        @objc func handleLong(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began else { return }
            let p = g.location(in: self)
            onLongPress?(previewLayer.captureDevicePointConverted(fromLayerPoint: p), p)
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        v.backgroundColor = .black
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(PreviewView.handleTap)))
        let lp = UILongPressGestureRecognizer(target: v, action: #selector(PreviewView.handleLong))
        lp.minimumPressDuration = 0.5
        v.addGestureRecognizer(lp)
        return v
    }

    func updateUIView(_ v: PreviewView, context: Context) {
        v.onTap = onTap
        v.onLongPress = onLongPress
        v.setNeedsLayout()   // a 180° turn keeps the bounds but needs a new preview angle
    }
}
