import Foundation
import ImageIO
import OSLog
import SwiftData

/// Why a helper's photo isn't with its job yet. It stays on this phone with
/// its picture, listed (`CrewSync.heldPhotos`), and is looked at again at the
/// next import.
nonisolated enum CrewPhotoHold: Equatable {
    /// Nothing here is made of its report, which may still come.
    case waitingForReport
    /// Its name isn't an ID: it couldn't be told from a copy of itself.
    case unusable
    /// Its picture can't be read, and the zone is gone: there is no other copy.
    case unreadable
    /// It couldn't be saved.
    case notSaved
}

nonisolated struct CrewHeldPhoto: Equatable {
    /// The photo's record name, and its report's.
    var name: String
    var report: String
    var hold: CrewPhotoHold
    /// When iCloud got it; when it was taken, if iCloud didn't say.
    var arrivedAt: Date
    /// Saves that failed in a row.
    var failures = 0

    /// How long a photo waits for its report before the owner is asked.
    static let waitsAtMost: TimeInterval = 7 * 86_400

    /// Whether it is to be listed as one with no job.
    func hasNoJob(at now: Date) -> Bool {
        switch hold {
        case .waitingForReport: now.timeIntervalSince(arrivedAt) >= Self.waitsAtMost
        case .unusable: true
        case .unreadable, .notSaved: false
        }
    }
}

/// Puts a helper's photo with what was made of its report: a job, billed or
/// not, or a passed stop's check or missed stop. It changes nothing else, so
/// it can come at any time. `StopPhoto.id` is the photo's own ID, by which it
/// is known again. Each has a context and a save of its own.
@MainActor
struct CrewPhotoImporter {
    let container: ModelContainer
    let operatorID: String
    /// Whose gallery a photo goes to if the owner deleted what its report made.
    var clientOfDeleted: [String: String] = [:]
    var save: @MainActor (ModelContext) throws -> Void = { try $0.save() }

    enum Place: Equatable {
        case alreadyIn, noReport, found
        /// The owner deleted its job: it goes to the client's gallery, as the
        /// photos that were with that job did.
        case gallery
    }

    func place(of photo: CrewPhoto, id: UUID) throws -> Place {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return try find(photo, id: id, in: context).place
    }

    /// Saves it with `picture` where it belongs, if it isn't in yet.
    func attach(_ photo: CrewPhoto, id: UUID, picture: Data, arrivedAt: Date) throws -> Place {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let (place, successor) = try find(photo, id: id, in: context)
        guard place == .found || place == .gallery else { return place }
        let (clientID, routeID) = switch successor {
        case .job(let job): (job.clientID, job.routeID)
        case .pass(.check(let check)): (check.clientID, "")
        case .pass(.missed(let missed)): (missed.clientID, missed.routeID)
        case nil: (clientOfDeleted[photo.reportID] ?? "", "")
        }
        let stored = StopPhoto(operatorID: operatorID, clientID: clientID, routeID: routeID, isBefore: photo.isBefore, imageData: picture)
        stored.id = id
        stored.crewReportID = photo.reportID
        stored.caption = photo.caption
        stored.takenAt = CrewPhotos.signed(photo.takenAt > .distantPast ? photo.takenAt : arrivedAt,
                                           isShown: photo.capturedAt == nil)
        stored.capturedAt = photo.capturedAt
        stored.captureSourceRaw = photo.captureSource
        successor?.take(stored, of: photo.reportID)
        context.insert(stored)
        try save(context)
        return place
    }

    private func find(_ photo: CrewPhoto, id: UUID, in context: ModelContext) throws -> (place: Place, successor: CrewPasses.Successor?) {
        guard try context.fetchCount(FetchDescriptor<StopPhoto>(predicate: #Predicate { $0.id == id })) == 0 else { return (.alreadyIn, nil) }
        if let successor = try CrewPhotos.home(ofReport: photo.reportID, in: context) { return (.found, successor) }
        // Not of a client who is gone too: listed, like any photo with no job.
        guard let clientID = clientOfDeleted[photo.reportID].flatMap({ UUID(uuidString: $0) }),
              try context.fetchCount(FetchDescriptor<Client>(predicate: #Predicate { $0.id == clientID })) > 0 else { return (.noReport, nil) }
        return (.gallery, nil)
    }

    /// A picture as it is stored: no larger than the business's own, and with
    /// no location. nil: it can't be read, all of it. A file cut short can have
    /// a good header, which is all that `shrunk` reads of a small one.
    nonisolated static func readable(_ picture: Data) -> Data? {
        guard hasItsEnd(picture), let stored = PhotoSize.shrunk(picture, .photo) ?? PhotoCapture.removingLocation(from: picture),
              let source = CGImageSourceCreateWithData(stored as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.dataProvider?.data != nil else { return nil }
        return stored
    }

    /// Whether a JPEG or PNG goes on to its end mark. ImageIO decodes one that
    /// doesn't, with the rest of the picture grey, and says nothing of it.
    private nonisolated static func hasItsEnd(_ picture: Data) -> Bool {
        if picture.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return picture.range(of: Data("IEND".utf8), options: .backwards) != nil }
        guard picture.starts(with: [0xFF, 0xD8]) else { return true }
        // Past the parts before the picture itself: a small preview in one of
        // them has an end mark of its own.
        let bytes = [UInt8](picture)
        var at = 2
        while at + 3 < bytes.count, bytes[at] == 0xFF, bytes[at + 1] != 0xDA {
            at += bytes[at + 1] == 0xFF ? 1 : 2 + Int(bytes[at + 2]) << 8 + Int(bytes[at + 3])
        }
        return at < bytes.count && Data(bytes[at...]).range(of: Data([0xFF, 0xD9])) != nil
    }
}

/// Helpers' photos in the business's records.
enum CrewPhotos {
    /// Said on a job's page of the photos that came with it and can't be shown.
    static func unreadableText(_ count: Int) -> String {
        count == 1 ? "1 photo couldn't be read." : "\(count) photos couldn't be read."
    }

    /// What a report's photos are with: its job (of two devices' copies the
    /// one a merge keeps), or what was made of the stop when it was passed.
    static func home(ofReport name: String, in context: ModelContext) throws -> CrewPasses.Successor? {
        let named = try context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.crewReportID == name }))
        if let job = ServiceLog.oldest(named) { return .job(job) }
        guard let (run, stop) = CrewStopReport.runAndStop(fromName: name) else { return nil }
        // One that lost whose it is (put back from an older backup).
        let runID = run.uuidString, stopID = stop.uuidString
        let found = try context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.runID == runID && $0.stopID == stopID }))
        if let job = ServiceLog.oldest(found) { return .job(job) }
        return try CrewPasses.latest(of: CrewPasses.of(run: run, stop: stop, in: context)).map { .pass($0) }
    }

    /// `time` with a part of this device's own, in whole milliseconds, which is
    /// what iCloud keeps. Two devices can each take a photo in, and the copies
    /// are alike in everything else: without it each device could delete the
    /// copy the other keeps, and the photo is gone. Anywhere in its minute, so
    /// two are hardly ever the same; in its second if `isShown`, as the photo's
    /// own time (`displayTime`).
    static func signed(_ time: Date, isShown: Bool) -> Date {
        let span = isShown ? 1 : 60
        let start = (time.timeIntervalSinceReferenceDate / Double(span)).rounded(.down) * Double(span)
        return Date(timeIntervalSinceReferenceDate: start + Double(Int.random(in: 1..<span * 1_000)) / 1_000)
    }

    /// Those of `names` (photos' record names) that aren't in the records.
    static func notIn(_ context: ModelContext, of names: [String]) -> [String] {
        names.filter { name in
            guard let id = CrewRecordType.photo.id(fromName: name).flatMap({ UUID(uuidString: $0) }) else { return true }
            return (try? context.fetchCount(FetchDescriptor<StopPhoto>(predicate: #Predicate { $0.id == id }))) ?? 0 == 0
        }
    }

    /// `settle`, saved. After `CrewPasses.keep`, wherever that runs.
    static func keep(in context: ModelContext) {
        if (try? settle(in: context)) == true { try? context.save() }
    }

    /// Two devices can each take a photo in before hearing of the other: one
    /// copy is kept. And what a photo was with can be gone, folded into the
    /// other device's before the photo itself came: it goes where its report's
    /// photos are now. One whose job the owner deleted stays in the client's
    /// gallery. True if anything changed. With no helper's photo it reads
    /// nothing more, and never a picture.
    @discardableResult
    static func settle(in context: ModelContext) throws -> Bool {
        var fetch = FetchDescriptor<StopPhoto>(predicate: #Predicate { $0.crewReportID != "" })
        fetch.propertiesToFetch = [\.id, \.crewReportID, \.recordID, \.checkID, \.takenAt]
        let photos = try context.fetch(fetch)
        guard !photos.isEmpty else { return false }
        var changed = false, kept: [StopPhoto] = []
        for copies in Dictionary(grouping: photos, by: { $0.crewReportID + " " + $0.id.uuidString }).values {
            guard copies.count > 1, let first = copies.map(\.takenAt).min() else {
                kept += copies
                continue
            }
            for copy in copies {
                // Two that can't be told apart both stay (`signed`).
                if copy.takenAt.timeIntervalSince(first) < 0.0005 {
                    kept.append(copy)
                } else {
                    context.delete(copy)
                    changed = true
                }
            }
        }
        return try putBack(kept, in: context) || changed
    }

    private static func putBack(_ photos: [StopPhoto], in context: ModelContext) throws -> Bool {
        let jobs = Dictionary(grouping: try context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate {
            $0.crewReportID != ""
        })), by: \.crewReportID)
        let checks = try context.fetch(FetchDescriptor<TriggerCheck>(predicate: #Predicate {
            $0.performedByName != "" && $0.sourceRaw == "stop"
        }))
        let missed = try context.fetch(FetchDescriptor<MissedStop>())
        let passes = Dictionary(grouping: checks.map(CrewPass.check) + missed.map(CrewPass.missed), by: \.reportName)
        var changed = false
        for photo in photos {
            let report = photo.crewReportID
            if let copies = jobs[report] {
                if photo.checkID.isEmpty, copies.contains(where: { $0.id.uuidString == photo.recordID }) { continue }
                guard let job = ServiceLog.oldest(copies) else { continue }
                CrewPasses.Successor.job(job).take(photo, of: report)
            } else if photo.recordID.isEmpty, let pass = CrewPasses.latest(of: passes[report] ?? []) {
                let checkID = if case .check(let check) = pass { check.id.uuidString } else { "" }
                guard photo.checkID != checkID else { continue }
                CrewPasses.Successor.pass(pass).take(photo, of: report)
            } else {
                continue
            }
            changed = true
        }
        return changed
    }
}

nonisolated extension CrewStopReport {
    /// The run and stop in a report's record name; nil if it doesn't have them.
    static func runAndStop(fromName name: String) -> (run: UUID, stop: UUID)? {
        guard let id = recordType.id(fromName: name), id.count == 73,
              let run = UUID(uuidString: String(id.prefix(36))), let stop = UUID(uuidString: String(id.suffix(36))) else { return nil }
        return (run, stop)
    }
}
