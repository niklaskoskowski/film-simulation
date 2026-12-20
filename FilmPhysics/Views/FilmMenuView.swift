import SwiftUI

/// The film simulation menu: plain films and the saved recipes (custom slots C1…Cn).
struct FilmMenuView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(RecipeStore.self) private var recipes
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab
    @State private var editing: FilmRecipe?

    enum Tab: String, CaseIterable, Identifiable {
        case recipes = "Recipes", films = "Films"
        var id: String { rawValue }
    }

    init(startOnRecipes: Bool) {
        _tab = State(initialValue: startOnRecipes ? .recipes : .films)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Tab.allCases) { t in
                        Button { tab = t } label: {
                            VStack(spacing: 6) {
                                TechLabel(t.rawValue, color: tab == t ? Theme.text : Theme.label)
                                Rectangle().fill(tab == t ? Theme.accent : Color.clear).frame(height: 2)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                Rule()
                ScrollView {
                    switch tab {
                    case .films: films
                    case .recipes: recipeList
                    }
                }
            }
            .background(Theme.background)
            .navigationTitle("Film Simulation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if tab == .recipes {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            let base = settings.currentLook(recipes)
                            editing = FilmRecipe(name: "Recipe \(recipes.recipes.count + 1)", parameters: base.parameters)
                        } label: { Image(systemName: "plus") }
                    }
                }
            }
            .sheet(item: $editing) { r in
                RecipeEditorView(recipe: r, isNew: recipes.recipe(r.id) == nil)
            }
        }
    }

    private var films: some View {
        VStack(spacing: 0) {
            ForEach(FilmStock.all) { s in
                Button {
                    settings.selectFilm(s)
                    dismiss()
                } label: {
                    FilmRow(stock: s, selected: settings.activeRecipeID == nil && settings.defaultStockID == s.id)
                }
                .buttonStyle(.plain)
                Rule()
            }
            Text("A film on its own uses the stock's standard exposure, process and scan.")
                .font(.system(size: 12)).foregroundStyle(Theme.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
        }
        .padding(.horizontal, 16)
    }

    private var recipeList: some View {
        VStack(spacing: 0) {
            ForEach(Array(recipes.recipes.enumerated()), id: \.element.id) { i, r in
                let selected = settings.activeRecipeID == r.id
                HStack(spacing: 12) {
                    Button {
                        settings.activeRecipeID = r.id
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Rectangle().fill(selected ? Theme.accent : Color.clear).frame(width: 3, height: 38)
                            Text("C\(i + 1)")
                                .font(Theme.mono(12, weight: .bold))
                                .foregroundStyle(selected ? Color.black : Theme.text)
                                .frame(width: 34, height: 24)
                                .background(RoundedRectangle(cornerRadius: 3).fill(selected ? Theme.text : Color.clear))
                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.stroke, lineWidth: selected ? 0 : 1))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.name.uppercased()).font(Theme.display(18)).foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                TechLabel(r.summary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button { editing = r } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 1))
                    }
                    .foregroundStyle(Theme.text)
                    .accessibilityLabel("Edit \(r.name)")
                }
                .padding(.vertical, 8)
                Rule()
            }
            if recipes.recipes.isEmpty {
                TechLabel("No recipes yet · tap + to create one").padding(.top, 30)
            }
            Text("A recipe stores a film with its exposure, push/pull, bleach bypass, emulsion and scan settings. Every new frame gets its own crystal field.")
                .font(.system(size: 12)).foregroundStyle(Theme.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
        }
        .padding(.horizontal, 16)
    }
}

/// Create or edit a recipe with a live development preview of the latest frame.
struct RecipeEditorView: View {
    @State var recipe: FilmRecipe
    var isNew: Bool
    @Environment(RecipeStore.self) private var recipes
    @Environment(AppSettings.self) private var settings
    @Environment(FrameStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var preview = LookPreview()
    @State private var confirmDelete = false

    private var source: URL? { store.frames.first.map { store.originalURL($0) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LookPreviewView(preview: preview, hasSource: source != nil)
                    VStack(alignment: .leading, spacing: 6) {
                        TechLabel("Name")
                        TextField("Recipe name", text: $recipe.name)
                            .font(Theme.display(24))
                            .foregroundStyle(Theme.text)
                            .textInputAutocapitalization(.words)
                        Rule()
                    }
                    LookEditor(params: $recipe.parameters)
                    HStack(spacing: 10) {
                        Button("Use now") {
                            save()
                            settings.activeRecipeID = recipe.id
                            dismiss()
                        }
                        .buttonStyle(CameraButtonStyle(prominent: true))
                        if !isNew {
                            Button("Delete") { confirmDelete = true }
                                .buttonStyle(CameraButtonStyle(destructive: true))
                        }
                    }
                    .padding(.top, 6)
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle(isNew ? "New Recipe" : "Edit Recipe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                        dismiss()
                    }
                    .disabled(recipe.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { preview.request(source: source, parameters: recipe.parameters, cropZoom: store.frames.first?.cropZoom ?? 1) }
            .onChange(of: recipe.parameters) { _, p in preview.request(source: source, parameters: p, cropZoom: store.frames.first?.cropZoom ?? 1) }
            .confirmationDialog("Delete the recipe \"\(recipe.name)\"? Frames developed with it keep their look.",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete recipe", role: .destructive) {
                    if settings.activeRecipeID == recipe.id { settings.activeRecipeID = nil }
                    recipes.delete(recipe.id)
                    dismiss()
                }
            }
        }
    }

    private func save() {
        recipe.name = recipe.name.trimmingCharacters(in: .whitespaces)
        if recipe.name.isEmpty { recipe.name = "Recipe" }
        recipes.upsert(recipe)
    }
}
