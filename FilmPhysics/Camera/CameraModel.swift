@preconcurrency import AVFoundation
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
    var manualISO: Float = 640
    var manualShutter: Double = 1.0 / 60
    var lastError: String?
    private var pollTask: Task<Void, Never>?
    private var configuredMode: RawCaptureMode?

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
        service.focus(at: devicePoint, lock: false)
    }

    func longPress(devicePoint: CGPoint, layerPoint: CGPoint) {
        locked = true
        focusPoint = layerPoint
        service.focus(at: devicePoint, lock: true)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: Zoom

    var lensStops: [Float] { service.lensStops }
    private var pinchStart: Float?

    func selectLens(_ display: Float) {
        service.setZoom(display, animated: true)
    }

    func pinch(_ scale: CGFloat) {
        if pinchStart == nil { pinchStart = readout.zoom }
        let lo = lensStops.first ?? 1, hi = max(10, (lensStops.last ?? 1) * 2)
        let z = min(max((pinchStart ?? 1) * Float(scale), lo), hi)
        service.setZoom(z, animated: false)
    }

    func pinchEnded() { pinchStart = nil }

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
        service.capture { photo in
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
    }
}
