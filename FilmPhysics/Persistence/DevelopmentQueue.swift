import Foundation
import Observation
import UIKit

/// Serial, persisted development queue. Survives app restarts (state lives in FrameStore),
/// pauses for background/heat, supports pause/resume/cancel/fast develop per frame.
@MainActor
@Observable
final class DevelopmentQueue {
    let store: FrameStore
    let settings: AppSettings

    private(set) var activeFrameID: UUID?
    private(set) var activeVersionID: UUID?
    private(set) var progress: Double = 0
    private(set) var phase: String = ""
    private(set) var activePassIsPreview = false
    private(set) var activeSeconds: Double = 0
    private(set) var thermal = ThermalLevel(ProcessInfo.processInfo.thermalState)
    private(set) var lowStorage = false
    private(set) var lastError: String?
    var isQueuePaused = false {
        didSet {
            control?.update { [isQueuePaused] in $0.paused = isQueuePaused }
            poke()
        }
    }

    private var control: DevelopControl?
    private var worker: Task<Void, Never>?
    private var wakeup: CheckedContinuation<Void, Never>?
    private var activeSamples: [ThermalSample] = []
    private var suspended = false
    private var thermalObserver: NSObjectProtocol?

    init(store: FrameStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
    }

    func start() {
        guard worker == nil else { return }
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.thermal = ThermalLevel(ProcessInfo.processInfo.thermalState)
                self?.poke()
            }
        }
        worker = Task { [weak self] in await self?.run() }
    }

    func poke() {
        wakeup?.resume()
        wakeup = nil
    }

    func setSuspended(_ value: Bool) {
        suspended = value
        control?.update { $0.suspended = value }
        if !value { poke() }
    }

    // MARK: Queue info

    struct Job: Identifiable {
        var frame: FrameRecord
        var version: DevelopmentVersion
        var id: UUID { version.id }
    }

    /// All pending jobs, oldest first (FIFO).
    var jobs: [Job] {
        store.frames.reversed().flatMap { f in
            f.versions.filter { $0.status.isPending }.map { Job(frame: f, version: $0) }
        }
        .sorted { $0.version.createdAt < $1.version.createdAt }
    }

    var waitingCount: Int { jobs.filter { $0.version.id != activeVersionID }.count }
    var toDevelopCount: Int { jobs.count }

    func estimate(for version: DevelopmentVersion) -> Double {
        let spm = store.stats.secondsPerMegapixel ?? 0.9
        let full = Double(settings.estimateLongEdge)
        let preview = Double(AppSettings.fastLongEdge)
        let mp: (Double) -> Double = { $0 * $0 * 0.75 / 1_000_000 }
        if version.fastDevelop { return mp(preview) * spm + 1 }
        return (settings.previewFirst ? mp(preview) * spm : 0) + mp(full) * spm + 1.5
    }

    var activeRemaining: Double? {
        guard let vid = activeVersionID, let job = jobs.first(where: { $0.version.id == vid }) else { return nil }
        if progress > 0.06, activeSeconds > 0.5 {
            let passRemaining = activeSeconds * (1 - progress) / progress
            if activePassIsPreview, !job.version.fastDevelop {
                let full = Double(settings.estimateLongEdge)
                return passRemaining + full * full * 0.75 / 1_000_000 * (store.stats.secondsPerMegapixel ?? 0.9)
            }
            return passRemaining
        }
        return estimate(for: job.version)
    }

    var estimatedQueueSeconds: Double {
        var total = activeRemaining ?? 0
        for job in jobs where job.version.id != activeVersionID && job.version.status == .queued {
            total += estimate(for: job.version)
        }
        return total
    }

    // MARK: Actions

    func pause(_ versionID: UUID, frameID: UUID) {
        if versionID == activeVersionID {
            control?.update { $0.paused = true }
        }
        store.updateVersion(frameID: frameID, versionID: versionID) { $0.status = .paused }
    }

    func resume(_ versionID: UUID, frameID: UUID) {
        if versionID == activeVersionID {
            control?.update { $0.paused = false }
            store.updateVersion(frameID: frameID, versionID: versionID) { $0.status = .developing }
        } else {
            store.updateVersion(frameID: frameID, versionID: versionID) { $0.status = .queued }
        }
        poke()
    }

    func cancel(_ versionID: UUID, frameID: UUID) {
        if versionID == activeVersionID {
            control?.update { $0.cancelled = true }
        } else {
            store.updateVersion(frameID: frameID, versionID: versionID) { $0.status = .cancelled }
        }
    }

    func fastDevelop(_ versionID: UUID, frameID: UUID) {
        store.updateVersion(frameID: frameID, versionID: versionID) { $0.fastDevelop = true }
        if versionID == activeVersionID, !activePassIsPreview {
            control?.update { $0.fastRequested = true }
        }
    }

    func requeue(_ versionID: UUID, frameID: UUID) {
        store.updateVersion(frameID: frameID, versionID: versionID) {
            $0.status = .queued
            $0.errorMessage = nil
            $0.progress = 0
        }
        poke()
    }

    // MARK: Worker

    private func waitForWork() async {
        await withCheckedContinuation { c in
            wakeup?.resume()
            wakeup = c
        }
    }

    private func run() async {
        while !Task.isCancelled {
            if store.freeBytes < 400_000_000 {
                lowStorage = true
                try? await Task.sleep(for: .seconds(10))
                continue
            }
            lowStorage = false
            guard !isQueuePaused, !suspended,
                  let job = jobs.first(where: { $0.version.status == .queued }) else {
                await waitForWork()
                continue
            }
            await develop(job)
        }
    }

    private func develop(_ job: Job) async {
        guard let developer = FilmDeveloper.shared else {
            store.updateVersion(frameID: job.frame.id, versionID: job.version.id) {
                $0.status = .failed
                $0.errorMessage = DevelopError.noMetal.localizedDescription
            }
            return
        }
        let frameID = job.frame.id, versionID = job.version.id
        activeFrameID = frameID
        activeVersionID = versionID
        activeSamples = []
        activeSeconds = 0
        progress = 0
        lastError = nil
        store.stats.attempts += 1
        store.updateVersion(frameID: frameID, versionID: versionID) {
            $0.status = .developing
            $0.errorMessage = nil
        }
        defer {
            activeFrameID = nil
            activeVersionID = nil
            control = nil
            progress = 0
            phase = ""
        }

        let base = "\(frameID.uuidString)-\(versionID.uuidString)"
        var passes: [Bool] = job.version.fastDevelop ? [true] : (settings.previewFirst ? [true, false] : [false])
        var interrupted = job.version.interruptions > 0
        var lastResult: DevelopResult?
        var totalMegapixels = 0.0
        var passIndex = 0

        while passIndex < passes.count {
            let fast = passes[passIndex]
            activePassIsPreview = fast
            let current = store.frame(frameID)?.versions.first { $0.id == versionID } ?? job.version
            let req = DevelopRequest(
                sourceURL: store.originalURL(job.frame),
                stock: current.stock,
                parameters: current.parameters,
                longEdge: fast ? AppSettings.fastLongEdge : settings.developLongEdge,
                outputJPEG: store.developed.appendingPathComponent(base + ".jpg"),
                outputNegative: store.negatives.appendingPathComponent(base + "-neg.jpg"),
                outputGrainData: store.grainData.appendingPathComponent(base + ".bin"),
                outputThumbnail: store.developedThumbnailURL(current),
                cropZoom: job.frame.cropZoom ?? 1
            )
            let passCount = Double(passes.count), idx = Double(passIndex)
            let ctl = DevelopControl(
                isFast: fast,
                onProgress: { [weak self] p, phase in
                    Task { @MainActor in
                        guard let self else { return }
                        self.progress = (idx + p) / passCount
                        self.phase = (fast && passCount > 1 ? "Preview · " : "") + phase
                        self.store.updateVersion(frameID: frameID, versionID: versionID, persist: false) {
                            $0.progress = (idx + p) / passCount
                        }
                    }
                },
                onThermalTick: { [weak self] level, seconds in
                    Task { @MainActor in
                        guard let self else { return }
                        self.activeSamples = self.activeSamples.adding(level, seconds: seconds)
                        self.activeSeconds += seconds
                    }
                })
            ctl.update { [isQueuePaused, suspended] in
                $0.paused = isQueuePaused
                $0.suspended = suspended
            }
            if store.frame(frameID)?.versions.first(where: { $0.id == versionID })?.status == .paused {
                ctl.update { $0.paused = true }
            }
            control = ctl

            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try await developer.develop(req, control: ctl)
                }.value
                if ctl.state.wasInterrupted { interrupted = true }
                lastResult = result
                totalMegapixels += Double(result.width * result.height) / 1_000_000
                store.invalidateThumbnail(versionID)
                store.updateVersion(frameID: frameID, versionID: versionID) {
                    $0.outputFileName = base + ".jpg"
                    $0.negativeFileName = base + "-neg.jpg"
                    $0.grainDataFileName = base + ".bin"
                    $0.developedLongEdge = result.longEdge
                    $0.micrometersPerPixel = result.micrometersPerPixel
                }
                passIndex += 1
            } catch DevelopError.restartFast {
                interrupted = true
                passes = [true]
                passIndex = 0
            } catch DevelopError.cancelled {
                store.updateVersion(frameID: frameID, versionID: versionID) {
                    $0.status = .cancelled
                    $0.progress = 0
                }
                recordAttemptTime()
                return
            } catch {
                // GPU work is refused in the background: requeue instead of failing.
                if suspended || UIApplication.shared.applicationState != .active {
                    store.updateVersion(frameID: frameID, versionID: versionID) {
                        $0.status = .queued
                        $0.interruptions += 1
                    }
                    recordAttemptTime()
                    return
                }
                lastError = error.localizedDescription
                store.updateVersion(frameID: frameID, versionID: versionID) {
                    $0.status = .failed
                    $0.errorMessage = error.localizedDescription
                }
                recordAttemptTime()
                return
            }
        }

        // Give the last progress/thermal callbacks a moment to land on the main actor.
        await Task.yield()
        let samples = activeSamples
        let duration = samples.reduce(0) { $0 + $1.seconds }
        store.updateVersion(frameID: frameID, versionID: versionID) {
            $0.status = .finished
            $0.progress = 1
            $0.durationSeconds = duration
            $0.thermalSamples = $0.thermalSamples + samples
        }
        store.stats.completed += 1
        store.stats.record(samples: samples)
        if !interrupted, lastResult != nil {
            store.stats.addRun(DevelopmentRun(duration: duration,
                                              megapixels: totalMegapixels,
                                              fractions: samples.fractions, date: .now))
        }
        store.save()
    }

    private func recordAttemptTime() {
        store.stats.record(samples: activeSamples)
        store.save()
    }
}
