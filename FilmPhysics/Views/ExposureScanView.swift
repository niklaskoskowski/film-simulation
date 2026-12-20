import SwiftUI

/// Re-develops a frame with a changed look. Every change creates a new version;
/// the original is never touched. The current settings can be saved as a recipe.
struct ExposureScanView: View {
    let frame: FrameRecord
    @State var params: DevelopmentParameters
    var onDevelop: (DevelopmentParameters) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(FrameStore.self) private var store
    @Environment(RecipeStore.self) private var recipes
    @State private var newSeed = false
    @State private var preview = LookPreview()
    @State private var savedRecipe: FilmRecipe?

    private let base: DevelopmentParameters

    init(frame: FrameRecord, base: DevelopmentParameters, onDevelop: @escaping (DevelopmentParameters) -> Void) {
        self.frame = frame
        self.base = base
        _params = State(initialValue: base)
        self.onDevelop = onDevelop
    }

    private var stock: FilmStock { FilmStock.stock(id: params.filmStockID) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LookPreviewView(preview: preview, hasSource: true)
                    LookEditor(params: $params)
                    HStack(spacing: 8) {
                        TechLabel("Crystal field")
                        Rule()
                    }
                    Toggle(isOn: $newSeed) {
                        VStack(alignment: .leading, spacing: 2) {
                            TechLabel("New crystal seed", color: Theme.text)
                            Text("Off: same crystals, so only your changes differ.")
                                .font(.system(size: 12)).foregroundStyle(Theme.label)
                        }
                    }
                    .tint(Theme.accent)
                    VStack(spacing: 10) {
                        Button {
                            var p = params
                            if newSeed { p.seed = .random(in: 1...UInt32.max - 1) }
                            onDevelop(p)
                            dismiss()
                        } label: {
                            Text("Develop new version").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(CameraButtonStyle(prominent: true))
                        Button {
                            let r = FilmRecipe(name: "Recipe \(recipes.recipes.count + 1)", parameters: params)
                            savedRecipe = r
                        } label: {
                            Text("Save as recipe").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(CameraButtonStyle())
                    }
                    .padding(.top, 4)
                    Text("Halation and grain are properties of the simulated film, not overlays. The original stays untouched.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.label)
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle("Exposure & Scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Reset") {
                        let seed = params.seed
                        params = .defaults(for: stock, seed: seed)
                    }
                }
            }
            .onAppear { preview.request(source: store.originalURL(frame), parameters: params, cropZoom: frame.cropZoom ?? 1) }
            .onChange(of: params) { _, p in preview.request(source: store.originalURL(frame), parameters: p, cropZoom: frame.cropZoom ?? 1) }
            .sheet(item: $savedRecipe) { r in
                RecipeEditorView(recipe: r, isNew: true)
            }
        }
    }
}
