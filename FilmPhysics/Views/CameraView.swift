import PhotosUI
import SwiftUI

struct CameraView: View {
    @Binding var route: Route?
    @Binding var detailFrameID: UUID?

    @Environment(AppSettings.self) private var settings
    @Environment(FrameStore.self) private var store
    @Environment(DevelopmentQueue.self) private var queue
    @Environment(\.scenePhase) private var scenePhase
    @State private var camera = CameraModel()
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var toast: String?

    @Environment(RecipeStore.self) private var recipes
    @State private var showFilmMenu = false
    @State private var filmMenuOnRecipes = true

    private var look: Look { settings.currentLook(recipes) }
    private var recipeSlot: Int? {
        recipes.recipes.firstIndex { $0.id == settings.activeRecipeID }.map { $0 + 1 }
    }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                viewfinder
                Spacer(minLength: 8)
                dialPanel
                    .padding(.horizontal, 14)
                Spacer(minLength: 8)
                bottomBar
                    .padding(.horizontal, 22)
                    .padding(.bottom, 8)
            }

            if let toast {
                Text(toast.uppercased())
                    .font(Theme.mono(11, weight: .bold))
                    .tracking(1)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.black)
                    .overlay(Rectangle().strokeBorder(Theme.stroke, lineWidth: 0.5))
                    .foregroundStyle(Theme.text)
                    .transition(.opacity)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 64)
            }
        }
        .task {
            camera.startOrientationUpdates()
            // Remove capture-test files an earlier debug build left behind.
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            for f in (try? FileManager.default.contentsOfDirectory(atPath: caches.path)) ?? [] where f.hasPrefix("captest-") {
                try? FileManager.default.removeItem(at: caches.appendingPathComponent(f))
            }
            await camera.configure(rawMode: settings.rawMode)
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-debugCaptureTest") {
                for z: Float in [1, 2, 0.5, 4, 8] {
                    camera.selectLens(z)
                    try? await Task.sleep(for: .seconds(2.5))
                    print("CAPTURETEST zoom", z, "readout", camera.readout.zoom, "-> capturing")
                    camera.capture { photo in
                        print("CAPTURETEST zoom", z, "ok raw:", photo.isRAW, "bytes:", photo.data.count, "crop:", photo.cropZoom,
                              "corrupt:", SourceLoader.looksCorrupt(rawData: photo.data))
                    }
                    try? await Task.sleep(for: .seconds(5))
                }
                print("CAPTURETEST done")
            }
            #endif
        }
        .onChange(of: settings.rawMode) { _, mode in Task { await camera.configure(rawMode: mode) } }
        .onChange(of: route) { _, r in
            if r == nil, !showFilmMenu { camera.resume() } else if r != nil { camera.stop() }
        }
        .onChange(of: scenePhase) { _, p in
            if p == .active, route == nil { camera.resume() } else if p == .background { camera.stop() }
        }
        .sheet(isPresented: $showFilmMenu) {
            FilmMenuView(startOnRecipes: filmMenuOnRecipes)
                .presentationDetents([.large])
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 20,
                      matching: .images, preferredItemEncoding: .current)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            let look = self.look
            Task {
                let n = await Importer.importPicked(items, store: store, queue: queue, look: look)
                pickerItems = []
                show(n == 0 ? "Import failed" : "\(n) frame\(n == 1 ? "" : "s") queued")
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: Importer.fileTypes,
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var n = 0
            for url in urls {
                if (try? Importer.importFile(url: url, store: store, look: look)) != nil { n += 1 }
            }
            queue.poke()
            show(n == 0 ? "Import failed" : "\(n) frame\(n == 1 ? "" : "s") queued")
        }
    }

    private func show(_ message: String) {
        withAnimation { toast = message }
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            withAnimation { toast = nil }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                filmMenuOnRecipes = settings.activeRecipeID != nil
                showFilmMenu = true
            } label: {
                HStack(spacing: 10) {
                    Text(recipeSlot.map { "C\($0)" } ?? "STD")
                        .font(Theme.mono(11, weight: .heavy))
                        .foregroundStyle(Color.black)
                        .frame(minWidth: 34, minHeight: 22)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Theme.text))
                    VStack(alignment: .leading, spacing: 1) {
                        Text((look.recipeName ?? look.stock.name).uppercased())
                            .font(Theme.display(17))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        TechLabel(look.recipeName == nil ? "\(look.stock.family) · ISO \(look.stock.iso)" : look.stock.name)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Film simulation")
            Spacer(minLength: 4)
            Button { route = .queue } label: { ThermalGauge(level: queue.thermal, size: 40) }
                .accessibilityLabel("Development queue")
            Menu {
                Button { route = .stats } label: { Label("Statistics", systemImage: "chart.bar") }
                Button { route = .settings } label: { Label("Settings", systemImage: "gearshape") }
                Toggle(isOn: Binding(get: { settings.showGrid }, set: { settings.showGrid = $0 })) {
                    Label("Grid", systemImage: "grid")
                }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 40, height: 40)
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 1))
                    .foregroundStyle(Theme.text)
            }
        }
        .padding(.top, 4)
    }

    // MARK: Viewfinder

    private var viewfinder: some View {
        ZStack {
            switch camera.availability {
            case .ready:
                CameraPreview(session: camera.service.session,
                              onTap: { d, l in camera.tap(devicePoint: d, layerPoint: l) },
                              onLongPress: { d, l in camera.longPress(devicePoint: d, layerPoint: l) })
            case .unauthorized:
                cameraOff(title: "No camera access",
                          message: "Allow camera access in Settings to shoot. Import still works.",
                          showSettings: true)
            case .unavailable:
                cameraOff(title: "Camera off", message: "No camera on this device. Import RAW, DNG or JPEG to develop.",
                          showSettings: false)
            case .busy:
                cameraOff(title: "Camera busy", message: "The camera is in use or was interrupted. It restarts automatically.",
                          showSettings: false, retry: true)
            case .unknown:
                Color.black
            }
            if settings.showGrid, camera.availability == .ready {
                GridOverlay().allowsHitTesting(false)
            }
            if let p = camera.focusPoint {
                FocusSquare(locked: camera.locked)
                    .id("\(p.x)-\(p.y)-\(camera.locked)")
                    .position(p)
                    .allowsHitTesting(false)
            }
            if camera.flash { Color.black.opacity(0.85).allowsHitTesting(false) }
            VStack(spacing: 0) {
                HStack {
                    if camera.locked {
                        Button { camera.unlock() } label: {
                            TechLabel("AE-L  AF-L", color: Theme.accent)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .overlay(Rectangle().strokeBorder(Theme.accent, lineWidth: 1))
                        }
                    }
                    Spacer()
                    if camera.availability == .ready {
                        TechLabel(camera.formatLabel, color: Theme.text)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Color.black.opacity(0.55))
                    }
                }
                .padding(10)
                Spacer()
                if queue.thermal == .serious || queue.thermal == .critical {
                    TechLabel(queue.thermal == .critical ? "Overheated · development paused" : "Hot · development throttled",
                              color: Theme.accent)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.black.opacity(0.7))
                        .padding(.bottom, 6)
                }
                if camera.availability == .ready, camera.lensStops.count > 1 {
                    lensBar.padding(.bottom, 8)
                }
                evfReadout
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { v in camera.pinch(v.magnification) }
                .onEnded { _ in camera.pinchEnded() }
        )
    }

    /// Lens stops like the Camera app; the active one shows the live zoom.
    private var lensBar: some View {
        let z = camera.readout.zoom
        let active = camera.lensStops.last { z >= $0 - 0.05 } ?? camera.lensStops.first ?? 1
        return HStack(spacing: 6) {
            ForEach(camera.lensStops, id: \.self) { stop in
                let isActive = stop == active
                Button { camera.selectLens(stop) } label: {
                    Text(isActive ? Self.zoomText(z) : Self.zoomText(stop, short: true))
                        .font(Theme.mono(11, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(isActive ? Color.black : Theme.text)
                        .rotationEffect(.degrees(camera.uiRotation))
                        .frame(minWidth: 38, minHeight: 28)
                        .background(RoundedRectangle(cornerRadius: 3).fill(isActive ? Theme.text : Color.black.opacity(0.55)))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(isActive ? Color.clear : Theme.stroke, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom \(Self.zoomText(stop))")
            }
        }
    }

    static func zoomText(_ z: Float, short: Bool = false) -> String {
        let rounded = (z * 10).rounded() / 10
        let s = rounded == rounded.rounded() ? String(format: "%.0f", rounded) : String(format: "%.1f", rounded)
        let t = short && rounded < 1 ? String(s.dropFirst()) : s   // ".5" like the Camera app
        return t + "×"
    }

    /// Bottom info line inside the finder, like an electronic viewfinder.
    private var evfReadout: some View {
        HStack(spacing: 0) {
            evf(camera.manual ? "M" : "A", accent: camera.manual)
            Spacer()
            evf(camera.availability == .ready ? formatShutter(camera.readout.exposureSeconds) : "—")
            Spacer()
            evf("ISO " + (camera.availability == .ready ? formatISO(camera.readout.iso) : "—"))
            Spacer()
            evf(String(format: "%+.1f", camera.manual ? 0 : camera.bias))
            Spacer()
            Button { route = .queue } label: {
                HStack(spacing: 4) {
                    if queue.toDevelopCount > 0 { Circle().fill(Theme.accent).frame(width: 6, height: 6) }
                    evf("DEV \(queue.toDevelopCount)")
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.55))
    }

    private func evf(_ text: String, accent: Bool = false) -> some View {
        Text(text)
            .font(Theme.mono(12, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(accent ? Theme.accent : Theme.text)
    }

    private func cameraOff(title: String, message: String, showSettings: Bool, retry: Bool = false) -> some View {
        ZStack {
            Theme.panel
            VStack(spacing: 12) {
                Text(title.uppercased()).font(Theme.display(22)).foregroundStyle(Theme.text)
                Text(message)
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.label)
                    .padding(.horizontal, 30)
                if showSettings {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(CameraButtonStyle(prominent: true))
                }
                if retry {
                    Button("Retry") { camera.resume() }
                        .buttonStyle(CameraButtonStyle(prominent: true))
                }
                Button("Import from Photos") { showPhotoPicker = true }
                    .buttonStyle(CameraButtonStyle())
                    .padding(.top, 4)
            }
        }
    }

    // MARK: Dials

    private var dialPanel: some View {
        HStack(alignment: .center, spacing: 12) {
            Button { camera.manual.toggle() } label: {
                VStack(spacing: 2) {
                    Text(camera.manual ? "M" : "A")
                        .rotationEffect(.degrees(camera.uiRotation))
                        .font(Theme.mono(18, weight: .bold))
                        .foregroundStyle(camera.manual ? Theme.accent : Theme.text)
                    TechLabel("Mode")
                }
                .frame(width: 48, height: 52)
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(camera.manual ? "Manual exposure" : "Automatic exposure")
            if camera.manual {
                VStack(spacing: 4) {
                    TickDial(value: Binding(get: { log2(Double(camera.manualISO)) },
                                            set: { camera.manualISO = Float(pow(2, $0)); camera.applyManual() }),
                             range: log2(Double(max(camera.readout.minISO, 25)))...log2(Double(max(camera.readout.maxISO, 100))),
                             step: 1.0 / 3, pointsPerStep: 9,
                             format: { "ISO " + formatISO(Float(pow(2, $0))) })
                    TickDial(value: Binding(get: { log2(camera.manualShutter) },
                                            set: { camera.manualShutter = pow(2, $0); camera.applyManual() }),
                             range: log2(max(camera.readout.minExposure, 1.0 / 16000))...log2(max(camera.readout.maxExposure, 1.0 / 30)),
                             step: 1.0 / 3, pointsPerStep: 9,
                             format: { formatShutter(pow(2, $0)) })
                        .padding(.top, 12)
                }
                .padding(.top, 12)
            } else {
                TickDial(value: Binding(get: { Double(camera.bias) }, set: { camera.bias = Float($0) }),
                         range: -3...3, step: 1.0 / 3, pointsPerStep: 15,
                         format: { String(format: "%+.1f EV", $0) },
                         tickLabel: { v in v == 0 ? "0" : String(format: "%+.0f", v) },
                         showsValue: false)
            }
        }
    }

    // MARK: Bottom

    private var bottomBar: some View {
        HStack(alignment: .center) {
            Button {
                detailFrameID = nil
                route = .lightTable
            } label: {
                LastFrameThumb().rotationEffect(.degrees(camera.uiRotation))
            }
            .accessibilityLabel("Light table")
            Spacer()
            Button(action: shoot) {
                ZStack {
                    Circle().strokeBorder(Theme.text, lineWidth: 2).frame(width: 78, height: 78)
                    Circle()
                        .fill(camera.isCapturing ? Theme.accent : Theme.text)
                        .frame(width: 64, height: 64)
                        .scaleEffect(camera.isCapturing ? 0.92 : 1)
                }
            }
            .disabled(camera.availability != .ready)
            .opacity(camera.availability == .ready ? 1 : 0.35)
            .accessibilityLabel("Shutter")
            Spacer()
            Menu {
                Button { showPhotoPicker = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
                Button { showFileImporter = true } label: { Label("From Files (DNG, RAW, JPEG)", systemImage: "folder") }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .light))
                    TechLabel("Import")
                }
                .rotationEffect(.degrees(camera.uiRotation))
                .frame(width: 58, height: 58)
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 1))
                .foregroundStyle(Theme.text)
            }
        }
    }

    private func shoot() {
        let look = self.look
        camera.capture { photo in
            Task {
                if photo.isRAW {
                    let data = photo.data
                    let corrupt = await Task.detached(priority: .userInitiated) { SourceLoader.looksCorrupt(rawData: data) }.value
                    if corrupt {
                        show("Capture failed · please shoot again")
                        return
                    }
                }
                save(photo, look: look)
            }
        }
    }

    private func save(_ photo: CapturedPhoto, look: Look) {
        let type: SourceType = photo.isRAW ? .cameraRAW : .cameraProcessed
        do {
            try store.addFrame(data: photo.data, fileExtension: photo.fileExtension, sourceType: type,
                               stock: look.stock, parameters: look.parameters.reseeded(),
                               cropZoom: photo.cropZoom)
            queue.poke()
            if !photo.isRAW { show("No RAW on this camera · HEIF fallback") }
        } catch {
            show("Could not save frame")
        }
    }
}

struct LastFrameThumb: View {
    @Environment(FrameStore.self) private var store
    @Environment(DevelopmentQueue.self) private var queue

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.panel)
            if let f = store.frames.first, let img = store.thumbnail(for: f) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 58, height: 58)
                    .clipped()
                    .opacity(f.status == .finished ? 1 : 0.55)
            } else {
                Image(systemName: "square.grid.3x3").font(.system(size: 16, weight: .light)).foregroundStyle(Theme.label)
            }
            if queue.activeFrameID != nil {
                Circle()
                    .trim(from: 0, to: queue.progress)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 26, height: 26)
            }
        }
        .frame(width: 58, height: 58)
        .overlay(Rectangle().strokeBorder(Theme.stroke, lineWidth: 1))
    }
}

struct GridOverlay: View {
    var body: some View {
        GeometryReader { g in
            Path { p in
                for i in 1...2 {
                    let x = g.size.width * CGFloat(i) / 3
                    let y = g.size.height * CGFloat(i) / 3
                    p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: g.size.height))
                    p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: g.size.width, y: y))
                }
            }
            .stroke(.white.opacity(0.18), lineWidth: 0.7)
        }
    }
}

struct FocusSquare: View {
    var locked: Bool
    @State private var appear = false

    var body: some View {
        Rectangle()
            .strokeBorder(locked ? Theme.accent : Theme.text, lineWidth: 1)
            .frame(width: 72, height: 72)
            .scaleEffect(appear ? 1 : 1.35)
            .opacity(appear ? 1 : 0)
            .onAppear { withAnimation(.spring(duration: 0.3)) { appear = true } }
    }
}
