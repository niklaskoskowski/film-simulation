import SwiftUI

struct StatsView: View {
    @Environment(FrameStore.self) private var store

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 12) {
                    ScreenHeader(title: "Statistics", subtitle: "Darkroom log")
                    HStack(spacing: 10) {
                        tile("Photos", "\(store.frames.count)")
                        tile("Completed", "\(store.stats.completed)/\(store.stats.attempts)")
                        tile("Active", formatDuration(store.stats.activeSeconds))
                    }
                    .padding(.horizontal, 16)

                    VStack(alignment: .leading, spacing: 10) {
                        TechLabel("Time per thermal state")
                        let total = max(1, ThermalLevel.allCases.reduce(0) { $0 + (store.stats.secondsPerLevel[$1] ?? 0) })
                        ForEach(ThermalLevel.allCases, id: \.self) { level in
                            let s = store.stats.secondsPerLevel[level] ?? 0
                            HStack {
                                Rectangle().fill(Theme.thermalColor(level)).frame(width: 6, height: 6)
                                Text(level.label).font(.system(size: 14)).foregroundStyle(Theme.text).frame(width: 70, alignment: .leading)
                                GeometryReader { g in
                                    Rectangle().fill(Theme.thermalColor(level))
                                        .frame(width: max(2, g.size.width * s / total))
                                }
                                .frame(height: 8)
                                ValueText(text: formatDuration(s), size: 12, color: Theme.label).frame(width: 52, alignment: .trailing)
                            }
                        }
                    }
                    .panel()
                    .padding(.horizontal, 16)

                    VStack(alignment: .leading, spacing: 10) {
                        TechLabel("Avg. full development")
                        ForEach(ThermalLevel.allCases, id: \.self) { level in
                            HStack {
                                Text(level.label).font(.system(size: 14)).foregroundStyle(Theme.text)
                                Spacer()
                                ValueText(text: store.stats.averageDuration(for: level).map { String(format: "%.1f s", $0) } ?? "—",
                                          size: 14, color: Theme.thermalColor(level))
                            }
                        }
                        Text("Only completed, uninterrupted developments count. Runs that span several thermal states are split proportionally. iOS reports thermal categories, not degrees.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.label)
                    }
                    .panel()
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 30)
            }
        }
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TechLabel(label)
            ValueText(text: value, size: 18)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }
}

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(FrameStore.self) private var store
    @State private var confirmPurge = false
    @State private var usage: Int64 = 0

    var body: some View {
        @Bindable var settings = settings
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                ScreenHeader(title: "Settings", subtitle: "FilmPhysics 1.0")
                Form {
                    Section("Film") {
                        Picker("Default stock", selection: $settings.defaultStockID) {
                            ForEach(FilmStock.all) { Text($0.name).tag($0.id) }
                        }
                        Picker("Default scan white balance", selection: $settings.defaultWhiteBalance) {
                            Text("Stock balance").tag(Float(0))
                            Text("Tungsten 3200 K").tag(Float(3200))
                            Text("Daylight 5500 K").tag(Float(5500))
                        }
                    }
                    Section {
                        if let caps = settings.capabilities, caps.modes.count > 1 {
                            Picker("RAW capture", selection: Binding(get: { caps.effective(settings.rawMode) },
                                                                     set: { settings.rawMode = $0 })) {
                                ForEach(caps.modes) { Text(caps.label($0)).tag($0) }
                            }
                        } else {
                            LabeledContent("RAW capture", value: rawSummary)
                        }
                        Picker("Development resolution", selection: $settings.workingLongEdge) {
                            ForEach(AppSettings.resolutionOptions, id: \.self) { Text(AppSettings.resolutionLabel($0)).tag($0) }
                        }
                    } header: {
                        Text("Capture & resolution")
                    } footer: {
                        Text((settings.capabilities.map { $0.explanation + " " } ?? "")
                             + "Original size keeps every captured pixel: the grain stays physically the same, each pixel just samples less film.")
                    }
                    Section {
                        Toggle("Quick preview before full quality", isOn: $settings.previewFirst)
                    } header: {
                        Text("Fast develop")
                    } footer: {
                        Text("Develops a \(AppSettings.fastLongEdge) px preview first so you see the frame sooner. Tap Fast on a frame in the queue to finish it at preview size only.")
                    }
                    Section("Storage") {
                        LabeledContent("Used by FilmPhysics", value: ByteCountFormatter.string(fromByteCount: usage, countStyle: .file))
                        Button("Delete developed files (keep originals)", role: .destructive) { confirmPurge = true }
                    }
                    Section("Privacy") {
                        Text("Every photo stays on this \(UIDevice.current.model). Development runs locally on the GPU. No account, no cloud, no analytics, no tracking, and your photos are never used to train AI. Developed files carry no location data.")
                            .font(.system(size: 13))
                    }
                    Section("How it works") {
                        Text("FilmPhysics exposes a simulated three-layer emulsion: crystals with random size and sensitivity develop when their local exposure crosses their threshold, then become dye clouds. Halation is light reflected from the film base that re-exposes the emulsion before development. The negative is then scanned, inverted and the orange mask removed.")
                            .font(.system(size: 13))
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .task { usage = await Task.detached { [root = store.root] in Self.size(of: root) }.value }
        .confirmationDialog("Delete all developed images? Originals stay, frames can be developed again.",
                            isPresented: $confirmPurge, titleVisibility: .visible) {
            Button("Delete developed files", role: .destructive) {
                store.purgeDevelopedFiles()
                usage = store.storageBytes
            }
        }
    }

    private var rawSummary: String {
        guard let caps = settings.capabilities else { return "Read when the camera starts" }
        return caps.modes.first.map(caps.label) ?? "Not available · HEIF \(caps.standardMP) MP"
    }

    nonisolated private static func size(of root: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
