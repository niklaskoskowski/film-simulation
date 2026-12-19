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

    private var stock: FilmStock { settings.defaultStock }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 10) {
                topBar
                viewfinder
                readoutPanel
                dialPanel
                bottomBar
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)

            if let toast {
                Text(toast)
                    .font(Theme.mono(12, weight: .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(Theme.panelHi))
                    .overlay(Capsule().strokeBorder(Theme.stroke))
                    .foregroundStyle(Theme.text)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 70)
            }
        }
        .task { await camera.configure(rawMode: settings.rawMode) }
        .onChange(of: settings.rawMode) { _, mode in Task { await camera.configure(rawMode: mode) } }
        .onChange(of: route) { _, r in
            if r == nil { camera.resume() } else { camera.stop() }
        }
        .onChange(of: scenePhase) { _, p in
            if p == .active, route == nil { camera.resume() } else if p == .background { camera.stop() }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 20,
                      matching: .images, preferredItemEncoding: .current)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                let n = await Importer.importPicked(items, store: store, settings: settings, queue: queue, stock: stock)
                pickerItems = []
                show(n == 0 ? "Import failed" : "\(n) frame\(n == 1 ? "" : "s") queued")
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: Importer.fileTypes,
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var n = 0
            for url in urls {
                if (try? Importer.importFile(url: url, store: store, settings: settings, stock: stock)) != nil { n += 1 }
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
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("FILMPHYSICS")
                    .font(Theme.mono(15, weight: .heavy))
                    .tracking(2)
                    .foregroundStyle(Theme.text)
                TechLabel("Analog")
            }
            Spacer()
            Menu {
                ForEach(FilmStock.all) { s in
                    Button {
                        settings.defaultStockID = s.id
                    } label: {
                        Label("\(s.name)  ·  ISO \(s.iso)", systemImage: s.id == stock.id ? "checkmark.circle.fill" : "film")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(Theme.color(stock.accentRGB)).frame(width: 8, height: 8)
                    Text(stock.name.uppercased())
                        .font(Theme.mono(11, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.label)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Capsule().fill(Theme.panelHi))
                .overlay(Capsule().strokeBorder(Theme.stroke))
            }
            Button { route = .queue } label: { ThermalGauge(level: queue.thermal, size: 40) }
            Menu {
                Button { route = .stats } label: { Label("Statistics", systemImage: "chart.bar") }
                Button { route = .settings } label: { Label("Settings", systemImage: "gearshape") }
                Toggle(isOn: Binding(get: { settings.showGrid }, set: { settings.showGrid = $0 })) {
                    Label("Grid", systemImage: "grid")
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Theme.panelHi))
                    .overlay(Circle().strokeBorder(Theme.stroke))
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
                cameraOff(title: "NO CAMERA ACCESS",
                          message: "Allow camera access in Settings to shoot. Import still works.",
                          showSettings: true)
            case .unavailable:
                cameraOff(title: "CAMERA OFF", message: "No camera on this device. Import RAW, DNG or JPEG to develop.",
                          showSettings: false)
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
            VStack {
                HStack {
                    if camera.locked {
                        Button { camera.unlock() } label: {
                            TechLabel("AE/AF LOCK", color: .black)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().fill(Theme.amber))
                        }
                    }
                    Spacer()
                    if camera.availability == .ready {
                        TechLabel(camera.formatLabel, color: camera.hasRAW ? Theme.green : Theme.amber)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(.black.opacity(0.55)))
                    }
                }
                Spacer()
                if queue.thermal == .serious || queue.thermal == .critical {
                    TechLabel(queue.thermal == .critical ? "Overheated · development paused" : "Hot · development throttled",
                              color: .black)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Theme.thermalColor(queue.thermal)))
                }
            }
            .padding(10)
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        .frame(maxHeight: .infinity)
    }

    private func cameraOff(title: String, message: String, showSettings: Bool) -> some View {
        ZStack {
            LinearGradient(colors: [Theme.panel, Theme.background], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 12) {
                Image(systemName: "camera.metering.unknown")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.label)
                Text(title).font(Theme.mono(15, weight: .heavy)).tracking(2).foregroundStyle(Theme.text)
                Text(message)
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.label)
                    .padding(.horizontal, 30)
                if showSettings {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button { showPhotoPicker = true } label: {
                    TechLabel("Import from Photos", color: Theme.amber)
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: Readouts

    private var readoutPanel: some View {
        HStack(spacing: 0) {
            readout("ISO", camera.availability == .ready ? "\(Int(camera.readout.iso.rounded()))" : "—")
            divider
            readout("Shutter", camera.availability == .ready ? formatShutter(camera.readout.exposureSeconds) : "—")
            divider
            readout("EV", String(format: "%+.1f", camera.manual ? 0 : camera.bias))
            divider
            Button { route = .queue } label: {
                readout("Queue", "\(queue.toDevelopCount)",
                        color: queue.toDevelopCount > 0 ? Theme.amber : Theme.text)
            }
        }
        .panel(padding: 8)
    }

    private var divider: some View {
        Rectangle().fill(Theme.stroke).frame(width: 1, height: 26)
    }

    private func readout(_ label: String, _ value: String, color: Color = Theme.text) -> some View {
        VStack(spacing: 2) {
            TechLabel(label)
            ValueText(text: value, size: 14, color: color)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Dials

    private var dialPanel: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("Mode", selection: Binding(get: { camera.manual }, set: { camera.manual = $0 })) {
                    Text("AUTO").tag(false)
                    Text("MANUAL").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 170)
                Spacer()
                TechLabel(camera.manual ? "ISO lock · shutter" : "Exposure bias")
            }
            if camera.manual {
                HStack(spacing: 12) {
                    TickDial(value: Binding(get: { log2(Double(camera.manualISO)) },
                                            set: { camera.manualISO = Float(pow(2, $0)); camera.applyManual() }),
                             range: log2(Double(max(camera.readout.minISO, 25)))...log2(Double(max(camera.readout.maxISO, 100))),
                             step: 1.0 / 3, pointsPerStep: 9,
                             format: { "ISO \(Int(pow(2, $0).rounded()))" })
                    TickDial(value: Binding(get: { log2(camera.manualShutter) },
                                            set: { camera.manualShutter = pow(2, $0); camera.applyManual() }),
                             range: log2(max(camera.readout.minExposure, 1.0 / 16000))...log2(max(camera.readout.maxExposure, 1.0 / 30)),
                             step: 1.0 / 3, pointsPerStep: 9,
                             format: { formatShutter(pow(2, $0)) })
                }
                .padding(.top, 10)
            } else {
                TickDial(value: Binding(get: { Double(camera.bias) }, set: { camera.bias = Float($0) }),
                         range: -3...3, step: 1.0 / 3, pointsPerStep: 16,
                         format: { String(format: "%+.1f EV", $0) })
                    .padding(.top, 10)
            }
        }
        .panel(padding: 10)
    }

    // MARK: Bottom

    private var bottomBar: some View {
        HStack(alignment: .center) {
            Button {
                detailFrameID = nil
                route = .lightTable
            } label: {
                LastFrameThumb()
            }
            .accessibilityLabel("Light table")
            Spacer()
            Button(action: shoot) {
                ZStack {
                    Circle().fill(Theme.panelHi).frame(width: 82, height: 82)
                    Circle().strokeBorder(Theme.stroke, lineWidth: 2).frame(width: 82, height: 82)
                    Circle().strokeBorder(Theme.text.opacity(0.85), lineWidth: 3).frame(width: 68, height: 68)
                    Circle()
                        .fill(camera.isCapturing ? Theme.amber : Theme.text)
                        .frame(width: 56, height: 56)
                        .scaleEffect(camera.isCapturing ? 0.9 : 1)
                }
            }
            .disabled(camera.availability != .ready)
            .opacity(camera.availability == .ready ? 1 : 0.4)
            .accessibilityLabel("Shutter")
            Spacer()
            Menu {
                Button { showPhotoPicker = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
                Button { showFileImporter = true } label: { Label("From Files (DNG, RAW, JPEG)", systemImage: "folder") }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "square.and.arrow.down.on.square")
                        .font(.system(size: 20, weight: .semibold))
                    TechLabel("Import")
                }
                .frame(width: 64, height: 64)
                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panelHi))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.stroke))
                .foregroundStyle(Theme.text)
            }
        }
        .padding(.horizontal, 6)
    }

    private func shoot() {
        let stock = self.stock
        camera.capture { photo in
            let type: SourceType = photo.isRAW ? .cameraRAW : .cameraProcessed
            do {
                try store.addFrame(data: photo.data, fileExtension: photo.fileExtension, sourceType: type,
                                   stock: stock, parameters: settings.parameters(for: stock))
                queue.poke()
                if !photo.isRAW { show("No RAW on this camera · HEIF fallback") }
            } catch {
                show("Could not save frame")
            }
        }
    }
}

struct LastFrameThumb: View {
    @Environment(FrameStore.self) private var store
    @Environment(DevelopmentQueue.self) private var queue

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(Theme.panelHi)
            if let f = store.frames.first, let img = store.thumbnail(for: f) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .opacity(f.status == .finished ? 1 : 0.55)
            } else {
                Image(systemName: "square.grid.3x3").foregroundStyle(Theme.label)
            }
            if queue.activeFrameID != nil {
                Circle()
                    .trim(from: 0, to: queue.progress)
                    .stroke(Theme.amber, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 30, height: 30)
            }
        }
        .frame(width: 64, height: 64)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.stroke))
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
        RoundedRectangle(cornerRadius: 4)
            .strokeBorder(locked ? Theme.amber : Theme.text, lineWidth: 1.5)
            .frame(width: 76, height: 76)
            .scaleEffect(appear ? 1 : 1.35)
            .opacity(appear ? 1 : 0)
            .onAppear { withAnimation(.spring(duration: 0.3)) { appear = true } }
    }
}
