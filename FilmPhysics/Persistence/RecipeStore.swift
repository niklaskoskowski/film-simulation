import Foundation
import Observation

/// A saved look, like a custom setting on a film camera: a film stock plus how it is
/// exposed, processed (push/pull, bleach bypass) and scanned. Applying a recipe to a
/// frame keeps every value and only draws a new crystal field.
struct FilmRecipe: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var createdAt: Date
    var parameters: DevelopmentParameters

    var stock: FilmStock { FilmStock.stock(id: parameters.filmStockID) }

    init(id: UUID = UUID(), name: String, createdAt: Date = .now, parameters: DevelopmentParameters) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.parameters = parameters
    }

    /// One-line technical summary, e.g. "Street 400N · Push +1 · 5500K".
    var summary: String {
        let p = parameters
        var parts = [stock.name]
        if let iso = p.filmISO { parts.append("ISO \(Int(iso))") }
        if p.pushStops != 0 { parts.append(String(format: p.pushStops > 0 ? "Push +%g" : "Pull %g", p.pushStops)) }
        if p.exposureEV != 0 { parts.append(String(format: "%+.1f EV", p.exposureEV)) }
        if p.silverRetention > 0 { parts.append("Bleach \(Int(p.silverRetention * 100))%") }
        if !stock.isMono { parts.append("\(Int(p.scan.whiteBalanceKelvin))K") }
        return parts.joined(separator: " · ")
    }
}

/// What the camera and the importer apply to a new frame.
struct Look: Sendable {
    var stock: FilmStock
    var parameters: DevelopmentParameters
    var recipeName: String?
}

@MainActor
@Observable
final class RecipeStore {
    private(set) var recipes: [FilmRecipe] = []
    private let url: URL

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FilmPhysics", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = base.appendingPathComponent("Recipes.json")
        if let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([FilmRecipe].self, from: data) {
            recipes = list
            // Recipes saved before the light filter existed get the new default once.
            let flag = "recipesLightAdaptationV1"
            if !UserDefaults.standard.bool(forKey: flag) {
                UserDefaults.standard.set(true, forKey: flag)
                for i in recipes.indices where recipes[i].name != "City Night" {
                    recipes[i].parameters.lightAdaptation = DevelopmentParameters.defaultLightAdaptation
                }
                save()
            }
            // The all-round profile arrives once as the first recipe (C1).
            let universalFlag = "recipesUniversalV1"
            if !UserDefaults.standard.bool(forKey: universalFlag) {
                UserDefaults.standard.set(true, forKey: universalFlag)
                if !recipes.contains(where: { $0.parameters.filmStockID == FilmStock.universal100.id }) {
                    recipes.insert(Self.universal, at: 0)
                }
                save()
            }
            // The film list was cut down: our own recipes for films that are gone go with them.
            // Recipes the user made keep working. The old file stays next to the new one.
            let cleanupFlag = "recipesFilmCleanupV1"
            if !UserDefaults.standard.bool(forKey: cleanupFlag) {
                UserDefaults.standard.set(true, forKey: cleanupFlag)
                try? data.write(to: base.appendingPathComponent("Recipes-before-cleanup.json"), options: .atomic)
                recipes = Self.cleanedUp(recipes)
                save()
            }
        } else {
            recipes = Self.starters
            save()
        }
    }

    func recipe(_ id: UUID?) -> FilmRecipe? {
        guard let id else { return nil }
        return recipes.first { $0.id == id }
    }

    func upsert(_ recipe: FilmRecipe) {
        if let i = recipes.firstIndex(where: { $0.id == recipe.id }) {
            recipes[i] = recipe
        } else {
            recipes.append(recipe)
        }
        save()
    }

    func delete(_ id: UUID) {
        recipes.removeAll { $0.id == id }
        save()
    }

    func move(from: IndexSet, to: Int) {
        recipes.move(fromOffsets: from, toOffset: to)
        save()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(recipes) { try? data.write(to: url, options: .atomic) }
    }

    /// Drops the built-in recipes of retired films; "City Night" moves to the new cinema film.
    static func cleanedUp(_ list: [FilmRecipe]) -> [FilmRecipe] {
        let builtIn: Set = ["Everyday Street", "Overexposed Portrait", "Vivid Landscape", "Archive", "Cinema Flat"]
        var out = list.filter { !($0.stock.isRetired && builtIn.contains($0.name)) }
        for i in out.indices where out[i].name == "City Night" && out[i].stock.isRetired {
            if let new = starters.first(where: { $0.name == "City Night" }) { out[i].parameters = new.parameters }
        }
        for new in starters where [FilmStock.fjColorC200.id, FilmStock.csCine800.id].contains(new.stock.id)
            && !out.contains(where: { $0.stock.id == new.stock.id }) {
            out.insert(new, at: min(1, out.count))
        }
        return out
    }

    /// All-round default look: clean, bright, fine grain (see `FilmStock.universal100`).
    static var universal: FilmRecipe {
        var p = DevelopmentParameters.defaults(for: .universal100, seed: 1)
        p.grainAmount = 0.85
        return FilmRecipe(name: "Universal", parameters: p)
    }

    /// A first set of looks so the recipe dial is not empty. Users can edit or delete them.
    static var starters: [FilmRecipe] {
        func make(_ name: String, _ stock: FilmStock, _ edit: (inout DevelopmentParameters) -> Void) -> FilmRecipe {
            var p = DevelopmentParameters.defaults(for: stock, seed: 1)
            edit(&p)
            return FilmRecipe(name: name, parameters: p)
        }
        return [
            Self.universal,
            make("Everyday C200", .fjColorC200) { _ in },
            // No light filter: tungsten film under daylight and street light keeps its cine-blue cast.
            make("City Night", .csCine800) { $0.lightAdaptation = 0 },
            make("Golden Hour", .summer200N) { $0.exposureEV = 0.3; $0.scan.whiteBalanceKelvin = 6000; $0.scan.saturation = 1.12 },
            make("Bleached Street", .street400N) { $0.pushStops = 1; $0.silverRetention = 0.6; $0.scan.saturation = 0.9 },
            make("Pushed Silver", .nocturneBW) { $0.pushStops = 2; $0.grainScale = 1.15 },
        ]
    }
}
