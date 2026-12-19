import SwiftUI

enum Route: String, Identifiable {
    case lightTable, queue, stats, settings
    var id: String { rawValue }
}

struct RootView: View {
    @State private var route: Route?
    @State private var detailFrameID: UUID?

    @Environment(FrameStore.self) private var store

    var body: some View {
        CameraView(route: $route, detailFrameID: $detailFrameID)
            .task {
                if DebugHooks.microscope != nil, let f = store.frames.first {
                    detailFrameID = f.id
                    route = .lightTable
                }
            }
            .fullScreenCover(item: $route) { r in
                switch r {
                case .lightTable: LightTableView(initialFrameID: detailFrameID)
                case .queue: QueueView()
                case .stats: StatsView()
                case .settings: SettingsView()
                }
            }
    }
}

/// Shared top bar for secondary screens: "TAP ANY PANEL TO RETURN" spirit, with a clear close.
struct ScreenHeader: View {
    var title: String
    var subtitle: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                TechLabel(subtitle ?? "FilmPhysics")
                Text(title)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.text)
            }
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Theme.panelHi))
                    .overlay(Circle().strokeBorder(Theme.stroke))
            }
            .foregroundStyle(Theme.text)
            .accessibilityLabel("Back to camera")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}
