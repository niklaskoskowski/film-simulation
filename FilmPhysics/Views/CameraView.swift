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
            GeometryReader { geo in
                if geo.size.width > geo.size.height {
                    landscape
                } else {
                    portrait
                }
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
        }
        .onChange(of: camera.availability) { _, a in
            if a == .ready, let caps = camera.capabilities { settings.capabilities = caps }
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

    private var portrait: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            viewfinder(aspect: 3.0 / 4.0)
            Spacer(minLength: 8)
            dialPanel
                .padding(.horizontal, 14)
            Spacer(minLength: 8)
            bottomBar
                .padding(.horizontal, 22)
                .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// iPad held sideways: a 4:3 finder as large as it gets and a slim bar on the right with
    /// everything stacked, the scales upright and the shutter at mid-height at the thumb.
    private var landscape: some View {
        HStack(spacing: 16) {
            viewfinder(aspect: 4.0 / 3.0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 14) {
                filmButton
                HStack(spacing: 12) {
                    VStack(spacing: 14) { dials(vertical: true) }
                        .frame(width: 88)
                    ZStack {
                        VStack(spacing: 10) {
                            menuButton
                            queueButton
                            Spacer()
                            importMenu
                            lightTableButton
                        }
                        VStack(spacing: 10) {
                            // Mirrors the space below, so the shutter stays exactly in the middle.
                            VStack(spacing: 6) {
                                modeButton
                                focusButton
                            }
                            shutterButton
                            Color.clear.frame(width: 48, height: 88)
                        }
                    }
                    .frame(width: 80)
                }
            }
            .frame(width: 180)
            .padding(.top, 4)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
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
            filmButton
            Spacer(minLength: 4)
            queueButton
            menuButton
        }
        .padding(.top, 4)
    }

    private var filmButton: some View {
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
    }

    private var queueButton: some View {
        Button { route = .queue } label: { ThermalGauge(level: queue.thermal, size: 40) }
            .accessibilityLabel("Development queue")
    }

    private var menuButton: some View {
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

    // MARK: Viewfinder

    private func viewfinder(aspect: CGFloat) -> some View {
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
        .aspectRatio(aspect, contentMode: .fit)
        .clipped()
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { v in camera.pinch(v.magnification) }
                .onEnded { _ in camera.pinchEnded() }
        )
    }

    /// Lens stops as 35 mm-equivalent focal lengths; the active one shows the live focal
    /// length. Above them: which of the physical cameras is in use and how far it is cropped.
    private var lensBar: some View {
        let z = camera.readout.zoom
        let active = camera.lensStops.last { z >= $0 - 0.05 } ?? camera.lensStops.first ?? 1
        return VStack(spacing: 6) {
            if let lens = camera.activeLens {
                let crop = lens.crop(atZoom: z)
                TechLabel(lens.name + " · \(lens.megapixels) MP" + (crop > 1.04 ? String(format: " · crop %.1f×", crop) : ""),
                          color: Theme.text)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.black.opacity(0.55))
            }
            HStack(spacing: 6) {
                ForEach(camera.lensStops, id: \.self) { stop in
                    let isActive = stop == active
                    Button { camera.selectLens(stop) } label: {
                        FocalLabel(text: isActive ? focalText(z) + "mm" : focalText(stop),
                                   active: isActive, rotation: camera.uiRotation)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(focalText(stop)) millimetres")
                }
            }
        }
    }

    /// 35 mm-equivalent focal length for a finder zoom (falls back to "1×" style without lens data).
    private func focalText(_ z: Float) -> String {
        guard let lens = camera.lens(forZoom: z), lens.focal > 0 else { return Self.zoomText(z) }
        return String(format: "%.0f", lens.focal(atZoom: z).rounded())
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
            VStack(spacing: 6) {
                modeButton
                focusButton
            }
            VStack(spacing: 12) { dials(vertical: false) }
                .padding(.top, camera.manual ? 12 : 0)
        }
    }

    private var modeButton: some View {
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
    }

    private var focusButton: some View {
        Button { camera.manualFocus.toggle() } label: {
            Text(camera.manualFocus ? "MF" : "AF")
                .font(Theme.mono(12, weight: .bold))
                .rotationEffect(.degrees(camera.uiRotation))
                .foregroundStyle(camera.manualFocus ? Theme.accent : Theme.text)
                .frame(width: 48, height: 30)
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!camera.manualFocusSupported && !camera.manualFocus)
        .opacity(camera.manualFocusSupported || camera.manualFocus ? 1 : 0.35)
        .accessibilityLabel(camera.manualFocus ? "Manual focus" : "Autofocus")
    }

    @ViewBuilder
    private func dials(vertical: Bool) -> some View {
        if camera.manual {
            TickDial(value: Binding(get: { log2(Double(camera.manualISO)) },
                                    set: { camera.manualISO = Float(pow(2, $0)); camera.applyManual() }),
                     range: log2(Double(max(camera.readout.minISO, 25)))...log2(Double(max(camera.readout.maxISO, 100))),
                     step: 1.0 / 3, pointsPerStep: 9,
                     format: { "ISO " + formatISO(Float(pow(2, $0))) }, vertical: vertical)
            TickDial(value: Binding(get: { log2(camera.manualShutter) },
                                    set: { camera.manualShutter = pow(2, $0); camera.applyManual() }),
                     range: log2(max(camera.readout.minExposure, 1.0 / 16000))...log2(max(camera.readout.maxExposure, 1.0 / 30)),
                     step: 1.0 / 3, pointsPerStep: 9,
                     format: { formatShutter(pow(2, $0)) }, vertical: vertical)
        } else {
            TickDial(value: Binding(get: { Double(camera.bias) }, set: { camera.bias = Float($0) }),
                     range: -3...3, step: 1.0 / 3, pointsPerStep: 15,
                     format: { String(format: "%+.1f EV", $0) },
                     tickLabel: { v in v == 0 ? "0" : String(format: "%+.0f", v) },
                     showsValue: false, vertical: vertical)
        }
        if camera.manualFocus {
            TickDial(value: Binding(get: { Double(camera.focusPosition) }, set: { camera.focusPosition = Float($0) }),
                     range: 0...1, step: 0.02, pointsPerStep: 6, majorEvery: 5,
                     format: { Self.focusText(Float($0)) }, vertical: vertical)
        }
    }

    /// Lens position as a distance hint: 0 = closest focus, 1 = infinity.
    static func focusText(_ p: Float) -> String {
        if p >= 0.98 { return "MF ∞" }
        if p <= 0.02 { return "MF close" }
        return String(format: "MF %.0f%%", p * 100)
    }

    // MARK: Bottom

    private var bottomBar: some View {
        HStack(alignment: .center) {
            lightTableButton
            Spacer()
            shutterButton
            Spacer()
            importMenu
        }
    }

    private var lightTableButton: some View {
        Button {
            detailFrameID = nil
            route = .lightTable
        } label: {
            LastFrameThumb().rotationEffect(.degrees(camera.uiRotation))
        }
        .accessibilityLabel("Light table")
    }

    private var shutterButton: some View {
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
    }

    private var importMenu: some View {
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
                               stock: look.stock, parameters: look.parameters.reseeded())
            queue.poke()
            if !photo.isRAW { show("No RAW on this camera · HEIF fallback") }
        } catch {
            show("Could not save frame")
        }
    }
}

/// One focal length in the lens bar. Held sideways the text turns, so the box gets tall
/// instead of wide and even "100mm" fits.
struct FocalLabel: View {
    var text: String
    var active: Bool
    var rotation: Double

    var body: some View {
        let sideways = abs(rotation) == 90
        Text(text)
            .font(Theme.mono(11, weight: .bold))
            .monospacedDigit()
            .fixedSize()
            .foregroundStyle(active ? Color.black : Theme.text)
            .padding(.horizontal, sideways ? 0 : 5)
            .rotationEffect(.degrees(rotation))
            .frame(width: sideways ? 34 : nil, height: sideways ? 48 : 28)
            .frame(minWidth: 34)
            .background(RoundedRectangle(cornerRadius: 3).fill(active ? Theme.text : Color.black.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(active ? Color.clear : Theme.stroke, lineWidth: 0.5))
            .contentShape(Rectangle())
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
