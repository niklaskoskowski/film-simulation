import ImageIO
import Photos
import SwiftUI

struct FrameDetailView: View {
    let frameID: UUID
    @Environment(FrameStore.self) private var store
    @Environment(DevelopmentQueue.self) private var queue
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var versionID: UUID?
    @State private var developedImage: UIImage?
    @State private var originalImage: UIImage?
    @State private var negativeImage: UIImage?
    @State private var viewMode: ViewMode = .developed
    @State private var split: CGFloat = 0.5
    @State private var holdingOriginal = false
    @State private var showScan = false
    @State private var showMicroscope = false
    @State private var confirmDelete = false
    /// Item-driven, so the sheet is built with the files (an isPresented sheet could open
    /// with the previous, empty list and showed a blank share sheet).
    @State private var share: ShareItem?
    @State private var exportBusy: String?
    @State private var message: String?

    enum ViewMode: String, CaseIterable, Identifiable {
        case developed = "Developed", compare = "Compare", negative = "Negative"
        var id: String { rawValue }
    }

    private var frame: FrameRecord? { store.frame(frameID) }
    private var version: DevelopmentVersion? {
        guard let f = frame else { return nil }
        if let id = versionID, let v = f.versions.first(where: { $0.id == id }) { return v }
        return f.latestFinished ?? f.latestVersion
    }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let frame {
                ScrollView {
                    VStack(spacing: 12) {
                        header(frame)
                        imageArea
                        modePicker
                        if let v = version, v.status != .finished { pendingPanel(frame, v) }
                        actions(frame)
                        info(frame)
                        if frame.versions.count > 1 { versionsPanel(frame) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 30)
                }
            }
            if let exportBusy {
                Color.black.opacity(0.5).ignoresSafeArea()
                VStack(spacing: 10) {
                    ProgressView()
                    TechLabel(exportBusy)
                }
                .panel()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            if DebugHooks.microscope != nil, version?.status == .finished { showMicroscope = true }
        }
        .task(id: "\(version?.id.uuidString ?? "")-\(version?.status.rawValue ?? "")-\(version?.outputFileName ?? "")") {
            await loadImages()
        }
        .editorPresentation(isPresented: $showScan) {
            if let frame, let version {
                ExposureScanView(frame: frame, base: version.parameters) { params in
                    store.addVersion(to: frame.id, parameters: params)
                    queue.poke()
                    versionID = nil
                    flash("New version queued")
                }
                .presentationDetents([.large])
            }
        }
        .fullScreenCover(isPresented: $showMicroscope) {
            if let frame, let version {
                GrainMicroscopeView(frame: frame, version: version, image: developedImage)
            }
        }
        .sheet(item: $share) { item in
            ShareSheet(items: item.urls).presentationDetents([.medium, .large])
        }
        .confirmationDialog("Delete this frame and all developed versions? The original is removed from FilmPhysics.",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete frame", role: .destructive) {
                store.deleteFrame(frameID)
                dismiss()
            }
        }
        .overlay(alignment: .top) {
            if let message {
                Text(message)
                    .font(Theme.mono(12, weight: .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.black)
                    .overlay(Rectangle().strokeBorder(Theme.stroke, lineWidth: 0.5))
                    .foregroundStyle(Theme.text)
                    .padding(.top, 60)
            }
        }
    }

    private func flash(_ text: String) {
        withAnimation { message = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { message = nil }
        }
    }

    // MARK: Sections

    private func header(_ f: FrameRecord) -> some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 40, height: 40)
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 1))
            }
            .foregroundStyle(Theme.text)
            VStack(alignment: .leading, spacing: 2) {
                Text((version?.stock.name ?? f.stock.name).uppercased())
                    .font(Theme.display(22))
                    .foregroundStyle(Theme.text)
                TechLabel(f.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
            Spacer()
            if let v = version { StatusBadge(status: v.status) }
        }
        .padding(.top, 8)
    }

    private var imageArea: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                switch viewMode {
                case .developed:
                    if let img = holdingOriginal ? originalImage : (developedImage ?? originalImage) {
                        Image(uiImage: img).resizable().scaledToFit()
                    }
                case .negative:
                    if let img = negativeImage {
                        Image(uiImage: img).resizable().scaledToFit()
                    } else {
                        TechLabel("Negative not available yet")
                    }
                case .compare:
                    if let dev = developedImage, let orig = originalImage {
                        ZStack {
                            Image(uiImage: orig).resizable().scaledToFit()
                            Image(uiImage: dev).resizable().scaledToFit()
                                .mask(alignment: .leading) {
                                    Rectangle().frame(width: geo.size.width * split)
                                }
                            Rectangle().fill(Theme.amber).frame(width: 2)
                                .position(x: geo.size.width * split, y: geo.size.height / 2)
                            HStack {
                                TechLabel("Developed", color: .white)
                                Spacer()
                                TechLabel("Original", color: .white)
                            }
                            .padding(8)
                            .frame(maxHeight: .infinity, alignment: .top)
                        }
                        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                            split = min(1, max(0, g.location.x / geo.size.width))
                        })
                    } else {
                        TechLabel("Develop first to compare")
                    }
                }
                if holdingOriginal {
                    TechLabel("Original", color: Theme.accent)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Color.black.opacity(0.7))
                        .overlay(Rectangle().strokeBorder(Theme.accent, lineWidth: 1))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(8)
                }
            }
            .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 30, perform: {}, onPressingChanged: { pressing in
                if viewMode == .developed { holdingOriginal = pressing }
            })
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipped()
    }

    private var aspect: CGFloat {
        if let img = developedImage ?? originalImage, img.size.height > 0 { return img.size.width / img.size.height }
        return 3.0 / 4.0
    }

    private var modePicker: some View {
        HStack {
            // A slide's film is already a positive: call it what it is.
            UnderlineTabs(items: ViewMode.allCases.map { m in
                (m, m == .negative && (version?.stock.isReversal ?? false) ? "Slide" : m.rawValue)
            }, selection: $viewMode)
        }
        .overlay(alignment: .bottom) {
            if viewMode == .developed {
                TechLabel("Hold image to see original").offset(y: 20)
            }
        }
        .padding(.bottom, viewMode == .developed ? 14 : 0)
    }

    private func pendingPanel(_ f: FrameRecord, _ v: DevelopmentVersion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TechLabel(v.status == .failed ? "Development failed" : "In development")
                Spacer()
                if queue.activeVersionID == v.id {
                    ValueText(text: "≈" + formatDuration(queue.activeRemaining ?? 0), size: 12, color: Theme.label)
                }
            }
            if v.status == .failed {
                Text(v.errorMessage ?? "Unknown error").font(.system(size: 13)).foregroundStyle(Theme.red)
                Button("Retry") { queue.requeue(v.id, frameID: f.id) }.buttonStyle(.bordered)
            } else if v.status == .cancelled {
                Button("Develop again") { queue.requeue(v.id, frameID: f.id) }.buttonStyle(.bordered)
            } else {
                ProgressView(value: queue.activeVersionID == v.id ? queue.progress : v.progress).tint(Theme.amber)
                TechLabel(queue.activeVersionID == v.id ? queue.phase : v.status.badge)
                JobCard(job: .init(frame: f, version: v))
            }
        }
        .panel()
    }

    private func actions(_ f: FrameRecord) -> some View {
        let finished = version?.status == .finished
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                actionButton("Exposure & Scan", "slider.horizontal.below.square.filled.and.square") { showScan = true }
                actionButton("Grain Microscope", "scope", enabled: finished) { showMicroscope = true }
            }
            HStack(spacing: 8) {
                Menu {
                    Button { shareJPEG() } label: { Label("Share JPEG (Display P3)", systemImage: "photo") }
                        .disabled(!finished)
                    Button { saveToPhotos() } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                        .disabled(!finished)
                    Button { Task { await exportTIFF() } } label: { Label("Render 16-bit TIFF", systemImage: "doc.richtext") }
                        .disabled(!finished)
                    Button { shareOriginal() } label: { Label("Original (\(f.originalFileName.split(separator: ".").last?.uppercased() ?? "RAW"))", systemImage: "doc") }
                } label: {
                    actionLabel("Export", "square.and.arrow.up")
                }
                actionButton("Develop Copy", "plus.square.on.square") {
                    if let v = version {
                        var p = v.parameters
                        p.seed = .random(in: 1...UInt32.max - 1)
                        store.addVersion(to: f.id, parameters: p)
                        queue.poke()
                        versionID = nil
                        flash("Copy queued with a new crystal seed")
                    }
                }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .regular))
                        .frame(width: 48, height: 48)
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 1))
                }
                .foregroundStyle(Theme.red)
            }
        }
    }

    private func actionButton(_ title: String, _ icon: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) { actionLabel(title, icon) }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
    }

    private func actionLabel(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title.uppercased()).font(Theme.mono(11, weight: .bold))
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 1))
        .foregroundStyle(Theme.text)
    }

    private func info(_ f: FrameRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Source", f.sourceType.label)
            if let e = f.exif {
                if let m = e.cameraModel { row("Camera", m) }
                let parts = [e.iso.map { "ISO \(Int($0))" }, e.shutterText, e.fNumber.map { String(format: "ƒ/%.1f", $0) },
                             e.focalLength.map { String(format: "%.0f mm", $0) }].compactMap { $0 }
                if !parts.isEmpty { row("Exposure", parts.joined(separator: " · ")) }
                if let w = e.pixelWidth, let h = e.pixelHeight { row("Original", "\(w) × \(h)") }
            }
            if let v = version {
                row("Stock", "\(v.stock.name) · ISO \(v.stock.iso)")
                if let d = v.durationSeconds { row("Development", String(format: "%.1f s", d)) }
                if let le = v.developedLongEdge { row("Developed", "\(le) px long edge · \(String(format: "%.1f", v.micrometersPerPixel ?? 0)) µm/px") }
                row("Seed", String(format: "%08X", v.parameters.seed))
                if !v.thermalSamples.isEmpty {
                    let total = v.thermalSamples.reduce(0) { $0 + $1.seconds }
                    row("Thermal", v.thermalSamples.map { "\($0.level.label) \(Int(($0.seconds / max(total, 0.001) * 100).rounded()))%" }
                        .joined(separator: " · "))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            TechLabel(k).frame(width: 100, alignment: .leading)
            Text(v).font(Theme.mono(12)).foregroundStyle(Theme.text)
            Spacer(minLength: 0)
        }
    }

    private func versionsPanel(_ f: FrameRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TechLabel("Versions")
            ForEach(Array(f.versions.enumerated()), id: \.element.id) { i, v in
                Button {
                    versionID = v.id
                } label: {
                    HStack {
                        Text("#\(i + 1)").font(Theme.mono(12, weight: .bold))
                        Text(v.stock.name).font(.system(size: 13))
                        Text(String(format: "%+.1f EV · %.0fK", v.parameters.exposureEV, v.parameters.scan.whiteBalanceKelvin))
                            .font(Theme.mono(10)).foregroundStyle(Theme.label)
                        Spacer()
                        StatusBadge(status: v.status)
                        if v.id == version?.id { Image(systemName: "checkmark").foregroundStyle(Theme.amber) }
                    }
                    .foregroundStyle(Theme.text)
                }
                .buttonStyle(.plain)
            }
        }
        .panel()
    }

    // MARK: Loading

    private func loadImages() async {
        guard let f = frame else { return }
        let devURL = version.flatMap { store.developedURL($0) }
        let negURL = version.flatMap { store.negativeURL($0) }
        let origURL = store.originalURL(f)
        let crop = f.cropZoom ?? 1
        let result = await Task.detached(priority: .userInitiated) {
            (Self.load(devURL), Self.load(origURL, crop: crop), Self.load(negURL))
        }.value
        developedImage = result.0
        originalImage = result.1
        negativeImage = result.2
    }

    nonisolated private static func load(_ url: URL?, maxPixel: Int = 2400, crop: Float = 1) -> UIImage? {
        guard let url, FileManager.default.fileExists(atPath: url.path),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard var cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        if crop > 1.001 {
            // Same centre crop the development applies (digital zoom at capture).
            let w = CGFloat(cg.width) / CGFloat(crop), h = CGFloat(cg.height) / CGFloat(crop)
            let r = CGRect(x: (CGFloat(cg.width) - w) / 2, y: (CGFloat(cg.height) - h) / 2, width: w, height: h).integral
            if let c = cg.cropping(to: r) { cg = c }
        }
        return UIImage(cgImage: cg)
    }

    // MARK: Export

    private var exportBaseName: String {
        guard let f = frame, let v = version else { return "FilmPhysics" }
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        return "FilmPhysics-\(v.stock.name.replacingOccurrences(of: " ", with: ""))-\(df.string(from: f.createdAt))"
    }

    private func tempCopy(_ url: URL, name: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: url, to: dest) } catch { return nil }
        return dest
    }

    private func shareJPEG() {
        guard let v = version, let url = store.developedURL(v), let copy = tempCopy(url, name: exportBaseName + ".jpg") else { return }
        share = ShareItem(urls: [copy])
    }

    private func shareOriginal() {
        guard let f = frame else { return }
        let ext = (f.originalFileName as NSString).pathExtension
        guard let copy = tempCopy(store.originalURL(f), name: exportBaseName + "-original." + ext) else { return }
        share = ShareItem(urls: [copy])
    }

    private func saveToPhotos() {
        guard let v = version, let url = store.developedURL(v) else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in flash("No permission to add to Photos") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.creationRequestForAssetFromImage(atFileURL: url)
            }) { ok, _ in
                Task { @MainActor in flash(ok ? "Saved to Photos" : "Saving failed") }
            }
        }
    }

    /// Re-develops deterministically (same seed) straight into a 16-bit TIFF.
    private func exportTIFF() async {
        guard let f = frame, let v = version, let dev = FilmDeveloper.shared else { return }
        exportBusy = "Rendering 16-bit TIFF…"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent(exportBaseName + ".tiff")
        let req = DevelopRequest(sourceURL: store.originalURL(f), stock: v.stock, parameters: v.parameters,
                                 longEdge: v.developedLongEdge ?? settings.developLongEdge, outputTIFF: out,
                                 cropZoom: f.cropZoom ?? 1)
        let control = DevelopControl(isFast: true, onProgress: { _, _ in }, onThermalTick: { _, _ in })
        do {
            _ = try await Task.detached { try await dev.develop(req, control: control) }.value
            exportBusy = nil
            share = ShareItem(urls: [out])
        } catch {
            exportBusy = nil
            flash("TIFF export failed")
        }
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
