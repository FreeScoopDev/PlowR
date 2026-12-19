import Foundation
import SwiftData

/// The helper's store: the owner's shared routes, stops, and services, on
/// the helper's phone, in the app's own route models so a run later works
/// on them unchanged. A container of its own, never the business's: it
/// mirrors to nothing (`cloudKitDatabase: .none`), its content comes only
/// from the crew zone (`CrewMaterializer`), and its schema is exactly the
/// three models, none of which holds money once written here.
enum CrewHelperStore {
    /// The only models the helper's store holds.
    static let models: [any PersistentModel.Type] = [PlowRoute.self, RouteStop.self, ServiceItem.self]

    /// The store in `files`' folder, which is prepared first (protected,
    /// left out of backups).
    static func container(in files: CrewHelperFiles) throws -> ModelContainer {
        try files.prepare()
        let configuration = ModelConfiguration(schema: Schema(models), url: files.storeFile,
                                               cloudKitDatabase: .none)
        let container = try ModelContainer(for: Schema(models), configurations: configuration)
        // Saves are explicit (CrewMaterializer saves each batch).
        container.mainContext.autosaveEnabled = false
        return container
    }

    /// A store in memory, for tests and the sample states. Autosave is off,
    /// as in every test container: saves are explicit.
    static func inMemory() throws -> ModelContainer {
        let configuration = ModelConfiguration(schema: Schema(models), isStoredInMemoryOnly: true,
                                               cloudKitDatabase: .none)
        let container = try ModelContainer(for: Schema(models), configurations: configuration)
        container.mainContext.autosaveEnabled = false
        return container
    }
}
