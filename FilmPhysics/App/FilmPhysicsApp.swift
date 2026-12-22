import SwiftUI

@main
struct FilmPhysicsApp: App {
    @State private var settings: AppSettings
    @State private var store: FrameStore
    @State private var queue: DevelopmentQueue
    @State private var recipes: RecipeStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let settings = AppSettings()
        let store = FrameStore()
        let recipes = RecipeStore()
        settings.adoptUniversalDefault(recipes)
        _recipes = State(initialValue: recipes)
        _settings = State(initialValue: settings)
        _store = State(initialValue: store)
        _queue = State(initialValue: DevelopmentQueue(store: store, settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(store)
                .environment(queue)
                .environment(recipes)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onAppear {
                    queue.start()
                    DebugHooks.run(store: store, queue: queue, settings: settings, recipes: recipes)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            queue.setSuspended(phase == .background)
            if phase == .background { store.save() }
        }
    }
}

/// Launch-argument hooks for automated testing (simulator).
enum DebugHooks {
    /// `-debugMicroscope <projection> <zoom> [<x> <y>]` opens the newest frame in the microscope (DEBUG only).
    nonisolated(unsafe) static var microscope: (projection: String, zoom: Double, center: SIMD2<Float>?)? = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-debugMicroscope"), i + 2 < args.count else { return nil }
        var center: SIMD2<Float>?
        if i + 4 < args.count, let x = Float(args[i + 3]), let y = Float(args[i + 4]) { center = SIMD2(x, y) }
        return (args[i + 1], Double(args[i + 2]) ?? 1, center)
        #else
        return nil
        #endif
    }()

    @MainActor
    static func run(store: FrameStore, queue: DevelopmentQueue, settings: AppSettings, recipes: RecipeStore) {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-autoImport"), i + 1 < args.count {
            let paths = args[i + 1].split(separator: ",").map(String.init)
            let stockID = args.firstIndex(of: "-stock").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            for path in paths {
                let url = URL(fileURLWithPath: path)
                var look = settings.currentLook(recipes)
                if let id = stockID {
                    let stock = FilmStock.stock(id: id)
                    look = Look(stock: stock, parameters: settings.parameters(for: stock))
                }
                if let r = args.firstIndex(of: "-recipe").flatMap({ $0 + 1 < args.count ? args[$0 + 1] : nil }),
                   let recipe = recipes.recipes.first(where: { $0.name == r }) {
                    look = Look(stock: recipe.stock, parameters: recipe.parameters, recipeName: recipe.name)
                }
                try? Importer.importFile(url: url, store: store, look: look)
            }
            queue.poke()
        }
        #endif
    }
}
