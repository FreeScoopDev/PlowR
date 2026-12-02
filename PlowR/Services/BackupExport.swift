import Foundation
import SwiftData

/// Back Up to a File: the signed-in business's records, its logo, and (when
/// asked) its job photos and receipts, written into one `.plowrbackup` in
/// PlowR's work folder, ready for the file exporter or Share. Off the main
/// actor, in contexts of its own; pictures are read a batch at a time, each
/// batch in a fresh context, so they're never all in memory. Any failure or
/// a cancel removes the file and says why in one line.
nonisolated enum BackupExport {
    struct Made: Equatable, Sendable {
        var url: URL
        var bytes: Int64
        var counts: [String: Int]
        /// Photos and receipts that couldn't be read, left out.
        var picturesLeftOut: Int
    }

    struct About: Sendable {
        var appVersion: String
        var appBuild: String

        static var current: About {
            let info = Bundle.main.infoDictionary ?? [:]
            return About(appVersion: info["CFBundleShortVersionString"] as? String ?? "",
                         appBuild: info["CFBundleVersion"] as? String ?? "")
        }
    }

    /// Pictures per context.
    static let batchSize = 20

    /// About how big the backup is before compression: the database's file
    /// for the records, and the photo folder when photos go in. From file
    /// sizes alone: nothing is read.
    static func estimate(storeURL: URL?, withPictures: Bool) -> Int64 {
        guard let storeURL else { return 0 }
        let size = (try? storeURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        let pictures = withPictures ? CheckPlowR.bytes(in: CheckPlowR.photoFolder(storeURL: storeURL)) : 0
        return Int64(size) + pictures
    }

    /// Writing needs twice the estimate free (the file, and room to spare
    /// while it's saved elsewhere). Nil when there's enough.
    static func spaceNeeded(estimate: Int64, available: Int64?) -> Int64? {
        guard let available else { return nil }
        let needed = estimate * 2
        return available >= needed ? nil : needed
    }

    static func availableSpace(at folder: URL) -> Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    @concurrent
    static func run(container: ModelContainer, operatorID: String, withPictures: Bool, now: Date = .now,
                    about: About = .current, folder: URL = Backup.workFolder(),
                    checkCancelled: @escaping @Sendable () throws -> Void = { try Task.checkCancellation() },
                    progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Made {
        try make(container: container, operatorID: operatorID, withPictures: withPictures, now: now, about: about,
                 folder: folder, checkCancelled: checkCancelled, progress: progress)
    }

    static func make(container: ModelContainer, operatorID: String, withPictures: Bool, now: Date,
                     about: About, folder: URL, checkCancelled: () throws -> Void,
                     progress: (Double) -> Void) throws -> Made {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw Backup.Problem.couldNotWrite
        }
        let writer = try BackupArchiveWriter(url: folder.appending(path: Backup.fileName(on: now)))
        do {
            let made = try write(into: writer, container: container, operatorID: operatorID,
                                 withPictures: withPictures, now: now, about: about,
                                 checkCancelled: checkCancelled, progress: progress)
            return made
        } catch is CancellationError {
            writer.abandon()
            throw Backup.Problem.cancelled
        } catch let problem as Backup.Problem {
            writer.abandon()
            throw problem
        } catch {
            writer.abandon()
            throw Backup.Problem.couldNotWrite
        }
    }

    private static func write(into writer: BackupArchiveWriter, container: ModelContainer, operatorID: String,
                              withPictures: Bool, now: Date, about: About, checkCancelled: () throws -> Void,
                              progress: (Double) -> Void) throws -> Made {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let tables = Backup.tables
        let profile = BusinessProfiles.current(try context.fetch(FetchDescriptor<BusinessProfile>()),
                                               operatorID: operatorID)
        var records: Backup.Records = [:]
        var included: [String: Set<UUID>] = [:]
        var picturesLeftOut = 0

        // Pictures' records, listed by id first: the pictures themselves
        // are read only in the batches below.
        var streamed: [String: [UUID]] = [:]
        for table in tables where table.streamsPictures {
            streamed[table.name] = try table.ids(in: context, operatorID: operatorID)
        }
        let pictureTotal = max(1, streamed.values.reduce(0) { $0 + $1.count })
        var picturesDone = 0

        for table in tables {
            try checkCancelled()
            if let ids = streamed[table.name], let folder = table.pictureFolder {
                var list: [Backup.Record] = []
                for start in stride(from: 0, to: ids.count, by: batchSize) {
                    try checkCancelled()
                    let batch = Array(ids[start..<min(start + batchSize, ids.count)])
                    // A context per batch: what it read goes with it.
                    let batchContext = ModelContext(container)
                    let result = try autoreleasepool {
                        try table.streamedRecords(ids: batch, in: batchContext, included: included,
                                                  withPictures: withPictures) { id, data in
                            try writer.add(Backup.entry(folder: folder, id: id), data: data)
                        }
                    }
                    list += result.records
                    picturesLeftOut += result.leftOut
                    picturesDone += batch.count
                    progress(0.1 + 0.8 * Double(picturesDone) / Double(pictureTotal))
                }
                records[table.name] = list
            } else {
                let list = try table.records(in: context, operatorID: operatorID, included: included, profile: profile)
                records[table.name] = list
            }
            included[table.name] = Set((records[table.name] ?? []).compactMap { record in
                record["id"].flatMap { try? UUID(backupValue: $0) }
            })
        }
        // The logo, always.
        if let logo = profile?.logoData, !logo.isEmpty, records[String(describing: BusinessProfile.self)]?.isEmpty == false {
            try writer.add(Backup.logoEntry, data: logo)
        }
        try checkCancelled()
        let recordsData = try Backup.encodedRecords(records)
        try writer.add(Backup.recordsEntry, data: recordsData)
        let counts = records.mapValues(\.count)
        let manifest = Backup.Manifest(appVersion: about.appVersion, appBuild: about.appBuild, madeAt: now,
                                       operatorID: operatorID, counts: counts, hasPhotos: withPictures,
                                       entries: writer.entries, photosLeftOut: picturesLeftOut)
        try writer.add(Backup.manifestEntry, data: try Backup.Manifest.encoded(manifest))
        try checkCancelled()
        try writer.finish()
        progress(1)
        let bytes = (try? writer.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        return Made(url: writer.url, bytes: Int64(bytes), counts: counts, picturesLeftOut: picturesLeftOut)
    }
}
