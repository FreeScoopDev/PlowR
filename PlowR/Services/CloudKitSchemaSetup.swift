#if DEBUG
import CoreData
import Foundation
import SwiftData

/// Puts every record type and field of PlowR's models into iCloud's
/// Development database, from the model itself, so it can be deployed to
/// Production before a release. A debug build only (Xcode builds use
/// Development; TestFlight and the App Store use Production).
///
/// iCloud's Production database can't add a field by itself: a release whose
/// models have one it lacks can't sync records that set it, and nothing in
/// the app says so. Development learns fields as records are saved, so a new
/// type or a field never given a value there was missing from the deploy.
/// Apple's `initializeCloudKitSchema()` creates them all, from a throwaway
/// store, without touching the app's own.
enum CloudKitSchemaSetup {
    /// The throwaway containers, kept until the app quits. A store with iCloud
    /// options starts importing in the background the moment it loads, and
    /// goes on after `initializeCloudKitSchema` returns. Removing the store
    /// and its file then, as this used to, stopped the app a few seconds
    /// after the schema was set up (an import saving into a store that was
    /// gone). So nothing is torn down here: the files go at the next run.
    @MainActor private static var kept: [NSPersistentCloudKitContainer] = []
    private static let filePrefix = "SchemaSetup-"

    @MainActor
    static func run() throws {
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: PlowRApp.models) else {
            throw CocoaError(.featureUnsupported)
        }
        if kept.isEmpty { removeLeftovers() }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(filePrefix)\(UUID().uuidString).store")
        let description = NSPersistentStoreDescription(url: url)
        description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(containerIdentifier: PlowRApp.iCloudContainer)
        description.shouldAddStoreAsynchronously = false
        let container = NSPersistentCloudKitContainer(name: "PlowRSchemaSetup", managedObjectModel: model)
        container.persistentStoreDescriptions = [description]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }
        kept.append(container)
        try container.initializeCloudKitSchema(options: [])
    }

    /// Deletes the throwaway stores earlier launches left behind (the store
    /// and its `-wal`, `-shm` and support files). Only before this launch has
    /// made one, so a store still in use is never touched.
    private static func removeLeftovers() {
        let folder = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(filePrefix) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
#endif
