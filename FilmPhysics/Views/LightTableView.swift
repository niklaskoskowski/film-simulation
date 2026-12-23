import SwiftUI

struct LightTableView: View {
    var initialFrameID: UUID?
    @Environment(FrameStore.self) private var store
    @State private var stockFilter: String?
    @State private var statusFilter: StatusFilter = .all
    @State private var path: [UUID] = []

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "All", developing = "In progress", finished = "Done", failed = "Errors"
        var id: String { rawValue }
        func matches(_ s: DevelopmentStatus) -> Bool {
            switch self {
            case .all: true
            case .developing: s.isPending
            case .finished: s == .finished
            case .failed: s == .failed || s == .cancelled
            }
        }
    }

    private var filtered: [FrameRecord] {
        store.frames.filter { f in
            (stockFilter == nil || f.filmStockID == stockFilter) && statusFilter.matches(f.status)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Theme.background.ignoresSafeArea()
                VStack(spacing: 10) {
                    ScreenHeader(title: "Light Table", subtitle: "\(store.frames.count) frames")
                    filters
                    if filtered.isEmpty {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: "film.stack").font(.system(size: 34)).foregroundStyle(Theme.label)
                            TechLabel("No frames yet")
                        }
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 2)], spacing: 2) {
                                ForEach(filtered) { f in
                                    NavigationLink(value: f.id) { FrameCell(frame: f) }
                                        .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 2)
                            .padding(.bottom, 24)
                        }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { id in
                FrameDetailView(frameID: id)
            }
        }
        .task {
            if let id = initialFrameID, path.isEmpty {
                try? await Task.sleep(for: .milliseconds(350))
                path = [id]
            }
        }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("All stocks", selected: stockFilter == nil) { stockFilter = nil }
                ForEach(FilmStock.all + FilmStock.retired.filter { r in store.frames.contains { $0.filmStockID == r.id } }) { s in
                    chip(s.name, selected: stockFilter == s.id) { stockFilter = s.id }
                }
                Rectangle().fill(Theme.stroke).frame(width: 0.5, height: 20)
                ForEach(StatusFilter.allCases) { f in
                    chip(f.rawValue, selected: statusFilter == f) { statusFilter = f }
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title.uppercased())
                .font(Theme.mono(10, weight: .bold))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 3).fill(selected ? Theme.text : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(selected ? Color.clear : Theme.stroke, lineWidth: 1))
                .foregroundStyle(selected ? Color.black : Theme.label)
        }
        .buttonStyle(.plain)
    }
}

struct FrameCell: View {
    let frame: FrameRecord
    @Environment(FrameStore.self) private var store
    @Environment(DevelopmentQueue.self) private var queue

    var body: some View {
        Color.black
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let img = store.thumbnail(for: frame) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .opacity(frame.status == .finished ? 1 : 0.45)
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if frame.status != .finished { StatusBadge(status: frame.status) }
                    Text(frame.stock.name.uppercased())
                        .font(Theme.mono(8, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(Color.black.opacity(0.65))
                }
                .padding(4)
            }
            .overlay(alignment: .top) {
                if frame.status == .developing, queue.activeFrameID == frame.id {
                    ProgressView(value: queue.progress)
                        .tint(Theme.accent)
                        .padding(6)
                }
            }
            .clipped()
    }
}
