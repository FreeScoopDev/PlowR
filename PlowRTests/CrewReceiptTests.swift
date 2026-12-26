import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// What the business tells a helper of their report, and what it goes by
/// itself: nothing is said to be received that isn't in the records, and
/// nothing the owner deleted comes back. Driven through `CrewSync` and a fake
/// engine; nothing reaches iCloud.
@MainActor
struct CrewReceiptTests {
    private typealias Crew = CrewImporterTests.Crew

    /// A receipt as iCloud brings it, last written by the business's account.
    static func fromOwner(_ receipt: CrewReceipt, by writer: String = CKCurrentUserDefaultName) -> CKRecord {
        CrewCloudRecordTests.Saved.make(receipt.record, by: CKCurrentUserDefaultName, changedBy: writer, at: receipt.importedAt)
    }

    private func receipt(_ report: String, _ revision: Int = 1, removed: Bool = false, at time: Date = Date(timeIntervalSince1970: 1_800_001_000)) -> CrewReceipt {
        CrewReceipt(reportID: report, importedAt: time, serviceRecordID: "x", problem: removed ? "removed" : "", revision: revision)
    }
    private func fetch(_ records: [CKRecord], deleted: [CrewDeletedRecord] = [], _ crew: Crew) {
        crew.sync.handle(.fetched(records: records, deletions: deleted))
    }
    private func deletion(_ name: String, _ type: CrewRecordType) -> CrewDeletedRecord {
        CrewDeletedRecord(zoneName: CrewSync.zoneName, name: name, type: type.rawValue)
    }
    private func queued(_ crew: Crew) -> [String] { crew.harness.engine?.allSaves.filter { $0.hasPrefix("receipt-") } ?? [] }
    private func kept(_ report: String, _ crew: Crew) -> CrewKeptReceipt? { crew.harness.saved().receipts[report] }

    /// iCloud takes every receipt waiting to go.
    private func iCloudSaves(_ crew: Crew) {
        let saved = crew.harness.saved().receipts.filter(\.value.isWaiting).keys.sorted()
            .compactMap { crew.sync.record(named: "receipt-" + $0) }
        crew.sync.handle(.sent(saved: saved, failed: [], deleted: [], failedDeletes: [:]))
    }
    private func refuse(_ report: String, _ problem: CrewSendProblem, theirs: CKRecord? = nil, _ crew: Crew) {
        crew.sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: "receipt-" + report, problem: problem, serverRecord: theirs)],
                               deleted: [], failedDeletes: [:]))
    }

    private func pass(_ crew: Crew, _ outcome: CrewStopReport.Outcome) -> CrewStopReport {
        crew.report {
            ($0.outcome, $0.cantServiceReason) = (outcome, "Gate locked")
            ($0.completedServiceIDs, $0.quantities, $0.serviceNames) = ([], [], [])
        }
    }
    private func photo(of report: CrewStopReport, _ crew: Crew) -> CrewPhoto {
        CrewPhoto(photoID: UUID().uuidString, reportID: report.recordName, isBefore: false, takenAt: crew.start + 300)
    }
    private func arrive(_ photo: CrewPhoto, _ crew: Crew, failed: Bool = false) async throws {
        let file = crew.harness.files.root.appending(path: "incoming-\(UUID().uuidString).jpg")
        try TestPicture.data(width: 40, height: 20).write(to: file)
        fetch([CrewCloudRecord.ckRecord(from: photo.record, zoneID: CrewCloudRecordTests.zone, imageFile: file)], crew)
        await crew.arrive([], failed: failed)
    }
    private func photos(_ crew: Crew) throws -> [StopPhoto] { try crew.fresh().fetch(FetchDescriptor<StopPhoto>()) }

    /// The owner deletes the one job there is, and the pass after its save.
    private func deleteJob(_ crew: Crew) async throws {
        let context = crew.fresh()
        ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
        try context.save()
        await crew.sync.publishNow()
    }

    // MARK: After the save

    @Test func aReceiptGoesOnlyOnceTheJobIsSaved() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report { $0.revision = 4 }, name = report.recordName
        crew.harness.now = crew.start + 5_000
        crew.harness.saveJob = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        await crew.arrive([report])
        await crew.sync.publishNow()
        #expect(queued(crew).isEmpty && kept(name, crew) == nil && crew.sync.record(named: "receipt-" + name) == nil)
        var queuedAtSave: [String]?
        crew.harness.saveJob = { [weak crew] in
            queuedAtSave = crew?.harness.engine?.allSaves.filter { $0.hasPrefix("receipt-") }
            #expect(crew?.harness.saved().receipts.isEmpty == true)
            try $0.save()
        }
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        #expect(queuedAtSave == [] && queued(crew) == ["receipt-" + name])
        let sent = try #require(crew.sync.record(named: "receipt-" + name).flatMap { CrewCloudRecord.crewRecord(from: $0)?.record })
        #expect(try CrewReceipt(record: sent) == CrewReceipt(reportID: name, importedAt: crew.start + 5_000,
                                                            serviceRecordID: crew.job().id.uuidString, revision: 4))
        // Once, however many passes, until iCloud has it; then never again.
        await crew.sync.publishNow()
        #expect(queued(crew).count == 1)
        iCloudSaves(crew)
        #expect(kept(name, crew)?.isWaiting == false && crew.sync.record(named: "receipt-" + name) == nil)
        await crew.relaunch()
        await crew.arrive([report])
        #expect(queued(crew).isEmpty)
    }

    /// A later version gets a receipt of its own, later than the one before
    /// even if this phone's clock went back.
    @Test func aLaterVersionIsAnsweredToo() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID(), first = crew.report(stop: stop), name = first.recordName
        crew.harness.now = crew.start + 9_000
        await crew.arrive([first])
        crew.harness.now = crew.start
        await crew.arrive([crew.report(stop: stop) { $0.revision = 2 }])
        let kept = try #require(kept(name, crew))
        #expect(kept.revision == 2 && kept.isWaiting)
        #expect((0.0005...0.002).contains(kept.importedAt.timeIntervalSince(crew.start + 9_000)))
        // What iCloud then says it saved is the first: the second still goes.
        crew.sync.handle(.sent(saved: [Self.fromOwner(receipt(name))], failed: [], deleted: [], failedDeletes: [:]))
        #expect(self.kept(name, crew)?.isWaiting == true && queued(crew).count == 2)
    }

    /// PlowR stops after the save and before the receipt: one of each.
    @Test(arguments: ["job", "billed", "belowTrigger", "cantService", "removed"])
    func stoppedBeforeTheReceipt(_ what: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = CrewStopReport.Outcome(rawValue: what).map { pass(crew, $0) } ?? crew.report(), name = report.recordName
        fetch([CrewCloudRecordTests.Saved.make(report.record, by: "_mike", changedBy: "_mike", at: crew.start + 700),
               CrewCloudRecordTests.Saved.make(crew.theRun.record, by: "_mike", changedBy: "_mike", at: crew.start)], crew)
        let before = crew.harness.saved()
        await crew.arrive([])
        let context = crew.fresh()
        if what == "billed" {
            try #require(WorkBilling.invoiceAll(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context), operatorID: "op", in: context)
                .invoices.count == 1)
        }
        if what == "removed" {
            // Deleted and saved, and no pass since.
            ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
            try context.save()
            #expect(kept(name, crew)?.isRemoved == false)
        } else {
            try crew.harness.files.save(before, for: "op")
        }
        await crew.relaunch()
        #expect(queued(crew) == ["receipt-" + name] && kept(name, crew)?.isRemoved == (what == "removed"))
        let jobs = try crew.jobs().count
        let passes = try crew.fresh().fetchCount(FetchDescriptor<TriggerCheck>()) + crew.fresh().fetchCount(FetchDescriptor<MissedStop>())
        #expect(jobs == (what == "job" || what == "billed" ? 1 : 0) && passes == (what == "belowTrigger" || what == "cantService" ? 1 : 0))
        #expect(crew.reportsHere.isEmpty)
    }

    /// With the zone gone nobody is told, and the work comes in.
    @Test func aGoneZoneGetsNoReceipt() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.harness.ownImportSucceeded = false
        await crew.arrive([crew.report { $0.clientID = UUID().uuidString }])
        crew.sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        crew.harness.ownImportSucceeded = true
        crew.sync.ownImportSucceeded()
        await crew.sync.publishNow()
        #expect(try crew.jobs().count == 1 && crew.harness.saved().receipts.isEmpty)
        #expect(crew.harness.engines.allSatisfy { !$0.allSaves.contains { $0.hasPrefix("receipt-") } })
    }

    // MARK: Publishing

    /// Routes changed, deleted, and tidied up take no receipt with them.
    @Test func publishingRoutesDeletesNoReceipt() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        iCloudSaves(crew)
        #expect(crew.sync.oldSharedItemCount == 0)
        crew.harness.context.delete(try #require(crew.route))
        try crew.harness.context.save()
        await crew.sync.publishNow()
        await crew.sync.removeOldSharedItems()
        #expect(crew.harness.engine?.allDeletes.isEmpty == false)
        await crew.relaunch()
        #expect(crew.harness.engines.allSatisfy { !$0.allDeletes.contains { $0.hasPrefix("receipt-") } })
        #expect(kept(report.recordName, crew)?.isWaiting == false)
    }

    // MARK: What iCloud says

    /// Every helper can write to the zone. One they wrote hides no job, and is
    /// written over: once a launch, not back and forth.
    @Test func aReceiptAHelperWroteCountsForNothing() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        fetch([Self.fromOwner(receipt(name, 9, removed: true), by: "_mike")], crew)
        #expect(crew.harness.saved().receipts.isEmpty)
        await crew.arrive([report])
        #expect(try crew.jobs().count == 1)
        iCloudSaves(crew)
        #expect(queued(crew).count == 1)
        for _ in 0..<3 { fetch([Self.fromOwner(receipt(name, 9, removed: true), by: "_mike")], crew) }
        #expect(kept(name, crew)?.revision == 1 && kept(name, crew)?.isRemoved == false && queued(crew).count == 2)
        iCloudSaves(crew)
        fetch([Self.fromOwner(receipt(name, 9), by: "_mike")], crew)
        #expect(queued(crew).count == 2 && kept(name, crew)?.revision == 1)
        // The business's own does.
        fetch([Self.fromOwner(receipt(name, 3))], crew)
        #expect(kept(name, crew)?.revision == 3 && kept(name, crew)?.isWaiting == false)
    }

    @Test func aRefusedReceiptGoesAgainOnlyIfItSaysMore() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report { $0.revision = 2 }, name = report.recordName
        await crew.arrive([report])
        #expect(queued(crew).count == 1)
        // Older, then newer but not the business's own: ours, on top of it.
        refuse(name, .serverRecordChanged, theirs: Self.fromOwner(receipt(name, 1)), crew)
        #expect(queued(crew).count == 2 && kept(name, crew)?.systemFields != nil && kept(name, crew)?.revision == 2)
        refuse(name, .serverRecordChanged, theirs: Self.fromOwner(receipt(name, 5), by: "_mike"), crew)
        #expect(queued(crew).count == 3 && kept(name, crew)?.revision == 2)
        // Gone: as new.
        refuse(name, .unknownItem, crew)
        #expect(queued(crew).count == 4 && kept(name, crew)?.systemFields == nil)
        // The engine tries again by itself.
        refuse(name, .willRetry, crew)
        await crew.sync.publishNow()
        #expect(queued(crew).count == 4)
        // Full: it waits for the next pass, and through a relaunch.
        refuse(name, .quotaExceeded, crew)
        #expect(queued(crew).count == 4 && kept(name, crew)?.isWaiting == true && crew.sync.status == .problem(.iCloudFull))
        await crew.sync.publishNow()
        #expect(queued(crew).count == 5)
        await crew.relaunch()
        #expect(queued(crew).count == 1)
        // The same version: iCloud's stands.
        refuse(name, .serverRecordChanged, theirs: Self.fromOwner(receipt(name, 2)), crew)
        #expect(queued(crew).count == 1 && kept(name, crew)?.isWaiting == false)
    }

    /// iCloud's copy can't be read as this report's receipt: ours goes on top
    /// of it, once for each refusal, and settles. Only the business's own from
    /// a newer PlowR is left alone, and ours waits for the next pass.
    @Test(arguments: ["noReport", "otherReport", "newer"], [false, true])
    func aRefusalByAReceiptThatCantBeReadEnds(_ what: String, _ isOwners: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), other = crew.report(after: 30), name = report.recordName
        await crew.arrive([report, other])
        try #require(queued(crew).count == 2)
        let theirs = unreadable(what, name, other: other.recordName, by: isOwners ? CKCurrentUserDefaultName : "_mike")
        let waits = what == "newer" && isOwners
        for refusals in 1...3 {
            refuse(name, .serverRecordChanged, theirs: theirs, crew)
            #expect(queued(crew).count == 2 + (waits ? 0 : refusals))
        }
        #expect(kept(name, crew)?.isWaiting == true && (kept(name, crew)?.systemFields == nil) == waits)
        #expect(kept(other.recordName, crew)?.systemFields == nil)
        if waits {
            await crew.sync.publishNow()
            #expect(queued(crew).count == 3)
            refuse(name, .serverRecordChanged, theirs: theirs, crew)
            #expect(queued(crew).count == 3)
        } else {
            let sent = try #require(crew.sync.record(named: "receipt-" + name))
            #expect(sent["reportID"] as? String == name && sent["format"] as? Int == 1)
            iCloudSaves(crew)
            await crew.sync.publishNow()
            #expect(kept(name, crew)?.isWaiting == false && queued(crew).count == 5)
        }
    }

    /// Refused with nothing to write it on: not again in answer to that.
    @Test func aRefusalThatShowsNoReceiptWaits() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        await crew.arrive([report])
        let otherType = CKRecord(recordType: "CrewRun", recordID: CKRecord.ID(recordName: "receipt-" + name, zoneID: CrewCloudRecordTests.zone))
        for theirs in [nil, otherType] {
            refuse(name, .serverRecordChanged, theirs: theirs, crew)
            #expect(queued(crew).count == 1 && kept(name, crew)?.isWaiting == true)
        }
        await crew.sync.publishNow()
        #expect(queued(crew).count == 2)
    }

    /// A fetch brings one: a helper's is written over once a launch, and the
    /// business's own from a newer PlowR stays.
    @Test(arguments: ["noReport", "otherReport", "newer"])
    func aFetchedReceiptThatCantBeReadIsWrittenOver(_ what: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), other = crew.report(after: 30), name = report.recordName
        await crew.arrive([report, other])
        iCloudSaves(crew)
        if what == "newer" { fetch([unreadable(what, name, other: other.recordName, by: CKCurrentUserDefaultName)], crew) }
        #expect(kept(name, crew)?.isWaiting == false && queued(crew).count == 2)
        for _ in 0..<2 {
            fetch([unreadable(what, name, other: other.recordName, by: "_mike")], crew)
            #expect(queued(crew).count == 3 && queued(crew).last == "receipt-" + name)
            iCloudSaves(crew)
        }
        #expect(kept(name, crew)?.isWaiting == false && kept(other.recordName, crew)?.isWaiting == false)
    }

    /// A record under the receipt's name that isn't this report's receipt.
    private func unreadable(_ what: String, _ name: String, other: String, by writer: String) -> CKRecord {
        let ck = Self.fromOwner(receipt(name), by: writer)
        switch what {
        case "noReport": ck["reportID"] = nil
        case "otherReport": ck["reportID"] = other
        default: ck["format"] = 2
        }
        return ck
    }

    /// A delete not sent yet isn't lost to the receipt it is to replace.
    @Test func aDeleteGoesOnTopOfAnotherDevicesReceipt() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        await crew.arrive([report])
        iCloudSaves(crew)
        try await deleteJob(crew)
        refuse(name, .serverRecordChanged, theirs: Self.fromOwner(receipt(name)), crew)
        fetch([Self.fromOwner(receipt(name))], crew)
        #expect(kept(name, crew)?.isRemoved == true && kept(name, crew)?.isWaiting == true)
        let sent = try #require(crew.sync.record(named: "receipt-" + name))
        #expect(sent["problem"] as? String == "removed" && sent["revision"] as? Int == 1)
    }

    /// It stays when its report goes, and goes back if someone deletes it
    /// before it is old.
    @Test func aReceiptOutlivesItsReport() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        crew.harness.now = crew.start
        await crew.arrive([report])
        iCloudSaves(crew)
        fetch([], deleted: [deletion(name, .stopReport)], crew)
        #expect(kept(name, crew)?.isReportGone == true && crew.harness.engine?.allDeletes.isEmpty == true)
        crew.harness.now = crew.start + 89 * 86_400
        fetch([], deleted: [deletion("receipt-" + name, .receipt)], crew)
        #expect(queued(crew).count == 2 && kept(name, crew)?.isWaiting == true)
        iCloudSaves(crew)
        crew.harness.now = crew.start + 90 * 86_400
        fetch([], deleted: [deletion("receipt-" + name, .receipt)], crew)
        #expect(queued(crew).count == 2 && kept(name, crew) == nil)
    }

    // MARK: Deleted by the owner

    /// A new phone's first fetch is cut short between a report and the receipt
    /// that says its job was deleted: nothing is made of it, also after a
    /// relaunch, until the rest has come.
    @Test func aFetchCutShortBringsNoDeletedJobBack() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report, crew)
        crew.sync.handle(.willFetch)
        fetch([CrewCloudRecordTests.Saved.make(report.record, by: "_mike", changedBy: "_mike", at: crew.start + 700),
               CrewCloudRecordTests.Saved.make(crew.theRun.record, by: "_mike", changedBy: "_mike", at: crew.start)], crew)
        crew.sync.handle(.zoneFetchEnded(zoneName: CrewSync.zoneName, failed: true))
        crew.sync.handle(.didFetch)
        await crew.sync.publishNow()
        await crew.relaunch()
        #expect(try crew.jobs().isEmpty && crew.holds == [.waitingForReceipt])
        crew.sync.handle(.willFetch)
        fetch([Self.fromOwner(receipt(report.recordName, removed: true)), Self.fromOwner(receipt(one.recordName, removed: true))], crew)
        crew.sync.handle(.zoneFetchEnded(zoneName: CrewSync.zoneName, failed: false))
        crew.sync.handle(.didFetch)
        await crew.sync.publishNow()
        #expect(try crew.jobs().isEmpty && crew.reportsHere.isEmpty && !crew.harness.saved().isFetchPartial)
    }

    /// The same of a photo, whose job is here.
    @Test func aFetchCutShortBringsNoDeletedPhotoBack() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), one = photo(of: report, crew)
        await crew.arrive([report])
        crew.sync.handle(.willFetch)
        try await arrive(one, crew, failed: true)
        #expect(try photos(crew).isEmpty)
        fetch([Self.fromOwner(receipt(one.recordName, removed: true))], crew)
        await crew.arrive([])
        #expect(try photos(crew).isEmpty && crew.sync.received.map(\.type) == ["CrewRun"])
    }

    /// The report comes again: to this device, once its crew state was erased
    /// (Remove from This Device, or a reinstall), once its state can't be read,
    /// after signing out and in, and to another device.
    @Test(arguments: ["again", "erased", "unreadable", "signedOut", "signedOutUnsent", "otherDevice"])
    func aDeletedJobStaysDeleted(_ how: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        await crew.arrive([report])
        try await deleteJob(crew)
        #expect(queued(crew).contains("receipt-" + name) && kept(name, crew)?.isRemoved == true && kept(name, crew)?.revision == 1)
        let inICloud = try #require(crew.sync.record(named: "receipt-" + name).flatMap { CrewCloudRecord.crewRecord(from: $0)?.record })
        let ck = Self.fromOwner(try CrewReceipt(record: inICloud))
        var here = crew
        switch how {
        case "erased":
            try crew.harness.files.eraseAll()
            try crew.harness.knowZone()
            await crew.relaunch()
        case "unreadable":
            try Data("bad".utf8).write(to: crew.harness.files.stateFile(for: "op"))
            crew.harness.look = .zone(business: nil)
            await crew.relaunch()
        case "signedOut", "signedOutUnsent":
            crew.sync.handle(.signedOut)
            crew.sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
            await crew.relaunch()
        case "otherDevice":
            here = try await Crew()
        default: break
        }
        defer { here.finish() }
        if how != "again" && how != "signedOutUnsent" { fetch([ck], here) }
        await here.arrive([report])
        #expect(try here.jobs().isEmpty && here.reportsHere.isEmpty && here.sync.heldReports.isEmpty)
        // One iCloud never had goes with the report that is there.
        if how == "signedOutUnsent" { #expect(queued(here) == ["receipt-" + name]) }
    }

    @Test(arguments: [CrewStopReport.Outcome.belowTrigger, .cantService])
    func aDeletedPassStaysDeleted(_ outcome: CrewStopReport.Outcome) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = pass(crew, outcome), one = photo(of: report, crew)
        await crew.arrive([report])
        try await arrive(one, crew)
        try #require(try photos(crew).count == 1)
        let context = crew.fresh()
        if let check = try context.fetch(FetchDescriptor<TriggerCheck>()).first {
            TriggerChecks.delete(check, in: context)
            try context.save()
        } else {
            let pat = try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
            ClientRemoval.delete(pat, keepingRecords: false, in: context)
        }
        await crew.sync.publishNow()
        #expect(kept(report.recordName, crew)?.isRemoved == true && kept(one.recordName, crew)?.isRemoved == true)
        await crew.arrive([report])
        #expect(try crew.fresh().fetchCount(FetchDescriptor<TriggerCheck>()) == 0 && crew.fresh().fetchCount(FetchDescriptor<MissedStop>()) == 0)
        #expect(crew.sync.heldReports.isEmpty)
    }

    /// The client goes with their records: so do their jobs, for good. Kept
    /// records are not deleted ones.
    @Test(arguments: [false, true])
    func aDeletedClientsJobsStayDeleted(_ keepsRecords: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        ClientRemoval.delete(crew.pat, keepingRecords: keepsRecords, in: crew.harness.context)
        await crew.sync.publishNow()
        await crew.arrive([report])
        #expect(try crew.jobs().count == (keepsRecords ? 1 : 0) && kept(report.recordName, crew)?.isRemoved == !keepsRecords)
        #expect(crew.sync.heldReports.isEmpty)
    }

    /// However much of a helper's goes with the client, crew sharing is told
    /// once, and writes its file once.
    @Test func aClientsDeleteIsToldOfOnce() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let reports = [crew.report(), crew.report(after: 30), pass(crew, .belowTrigger), pass(crew, .cantService)]
        let pictures = [photo(of: reports[0], crew), photo(of: reports[2], crew)]
        await crew.arrive(reports)
        for picture in pictures { try await arrive(picture, crew) }
        let told = Told()
        let observer = NotificationCenter.default.addObserver(forName: CrewRemovals.notification, object: crew.harness.container, queue: nil) {
            told.names.append(($0.userInfo?[CrewRemovals.key] as? [CrewRemoval] ?? []).map(\.name))
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        ClientRemoval.delete(crew.pat, keepingRecords: false, in: crew.harness.context)
        let all = Set(reports.map(\.recordName) + pictures.map(\.recordName))
        #expect(told.names.count == 1 && Set(told.names.joined()) == all && Set(crew.harness.saved().removals.keys) == all)
        await crew.sync.publishNow()
        #expect(all.allSatisfy { kept($0, crew)?.isRemoved == true })
        // One with nothing of a helper's: nothing is said.
        let sam = try #require(try crew.harness.context.fetch(FetchDescriptor<Client>()).first { $0.name == "Sam Roe" })
        ClientRemoval.delete(sam, keepingRecords: false, in: crew.harness.context)
        #expect(told.names.count == 1)
    }

    /// Posted on the main actor, where it is read.
    private final class Told: @unchecked Sendable { var names: [[String]] = [] }

    /// Not said until it is so: before the save, if it never is, while the
    /// other device's copy is there, or when two copies are made one.
    @Test func onlyWhatIsGoneIsSaidToBeDeleted() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        await crew.arrive([report])
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        ServiceLog.deleteRecord(job, in: context)
        await crew.sync.publishNow()
        #expect(kept(name, crew)?.isRemoved == false)
        // Never saved: forgotten at the next launch, also if it goes later.
        context.rollback()
        await crew.relaunch()
        #expect(crew.harness.saved().removals.isEmpty)

        let twin = ServiceRecord(operatorID: "op", sourceKey: "", source: .route), again = crew.fresh()
        let mine = try #require(try again.fetch(FetchDescriptor<ServiceRecord>()).first)
        ServiceRecord.Fields(of: mine).restore(to: twin)
        twin.createdAt = mine.createdAt + 5
        again.insert(twin)
        try again.save()
        ServiceLog.mergeDuplicates(in: again, now: .now + 90_000)
        try again.save()
        await crew.sync.publishNow()
        #expect(try crew.jobs().count == 1 && kept(name, crew)?.isRemoved == false)
        let third = ServiceRecord(operatorID: "op", sourceKey: "", source: .route), last = crew.fresh()
        let left = try #require(try last.fetch(FetchDescriptor<ServiceRecord>()).first)
        ServiceRecord.Fields(of: left).restore(to: third)
        last.insert(third)
        ServiceLog.deleteRecord(left, in: last)
        try last.save()
        await crew.sync.publishNow()
        #expect(kept(name, crew)?.isRemoved == false)
        try await deleteJob(crew)
        #expect(kept(name, crew)?.isRemoved == true)
    }

    /// The business's own check, and its own photo, are none of crew's.
    @Test func theBusinesssOwnDeletesSayNothing() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.fresh()
        let check = TriggerCheck(operatorID: "op", clientID: crew.pat.id.uuidString, clientName: "", placeID: "", day: crew.start)
        (check.sourceRaw, check.runID, check.stopID) = ("stop", UUID().uuidString, UUID().uuidString)
        let own = StopPhoto(operatorID: "op", clientID: crew.pat.id.uuidString, routeID: "", isBefore: false, imageData: Data())
        context.insert(check)
        context.insert(own)
        let job = ServiceRecord(operatorID: "op", sourceKey: "k", source: .route)
        context.insert(job)
        try context.save()
        TriggerChecks.delete(check, in: context)
        ServiceLog.deleteRecord(job, in: context)
        CrewRemovals.note([own], in: context)
        context.delete(own)
        try context.save()
        await crew.sync.publishNow()
        #expect(crew.harness.saved().receipts.isEmpty && crew.harness.saved().removals.isEmpty && queued(crew).isEmpty)
    }

    // MARK: Changed after the delete

    /// Listed, and in the log only if the owner says so: then as any job.
    @Test(arguments: [true, false])
    func aJobChangedAfterItsDeleteIsAskedAbout(_ adds: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID(), next = crew.report(stop: stop) { $0.revision = 2 }, name = next.recordName
        await crew.arrive([crew.report(stop: stop)])
        try await deleteJob(crew)
        iCloudSaves(crew)
        await crew.arrive([next])
        #expect(try crew.jobs().isEmpty && crew.holds == [.changedAfterDelete] && kept(name, crew)?.revision == 1)
        let before = queued(crew).count
        if adds {
            #expect(await crew.sync.addToLog(report: name))
            #expect(try crew.job().takenIn?.revision == 2)
            // An old copy of the delete, read meanwhile, doesn't undo that.
            fetch([Self.fromOwner(receipt(name, 2, removed: true))], crew)
        } else {
            crew.sync.dontAdd(report: name)
            #expect(try crew.jobs().isEmpty)
        }
        #expect(kept(name, crew)?.isRemoved == !adds && kept(name, crew)?.revision == 2 && queued(crew).count > before)
        await crew.arrive([next])
        #expect(try crew.jobs().count == (adds ? 1 : 0) && crew.sync.heldReports.isEmpty)
        // Deleted again, it is deleted.
        guard adds else { return }
        try await deleteJob(crew)
        await crew.arrive([next])
        #expect(try crew.jobs().isEmpty && kept(name, crew)?.isRemoved == true)
    }

    // MARK: Two receipts of one report

    private enum Kind: String, CaseIterable { case none, taken, older, unreadable, change, removed }

    private func made(_ kind: Kind, _ revision: Int, at offset: TimeInterval, job: String) -> CrewReceipt? {
        let problem = switch kind {
        case .none, .taken: ""
        case .older: "changed after invoicing"
        case .unreadable: CrewReceipt.unreadable
        case .change: CrewReceipt.changeUnreadable
        case .removed: CrewReceipt.removed
        }
        let namesJob = [.taken, .older, .change].contains(kind)
        return kind == .none ? nil : CrewReceipt(reportID: "report-r-s", importedAt: Date(timeIntervalSince1970: 1_800_000_000 + offset),
                                                 serviceRecordID: namesJob ? job : "", problem: problem, revision: revision)
    }

    /// Every pair of kinds: what comes of them with the first at a lower, the
    /// same, and a higher revision than the second. nil: neither is of a version
    /// that couldn't be read, and the one that was sent later stands, as ever.
    @Test func everyPairOfReceiptsComesToOneAnswer() throws {
        typealias Row = (one: Kind, other: Kind, jobStands: [Kind]?, noJob: [Kind]?)
        let table: [Row] = [
            (.taken, .unreadable, [.change, .change, .taken], [.unreadable, .unreadable, .taken]),
            (.older, .unreadable, [.change, .change, .older], [.unreadable, .unreadable, .older]),
            (.taken, .change, [.change, .change, .taken], [.change, .change, .taken]),
            (.older, .change, [.change, .change, .older], [.change, .change, .older]),
            (.unreadable, .change, [.change, .change, .change], [.unreadable, .unreadable, .unreadable]),
            (.unreadable, .unreadable, [.unreadable, .unreadable, .unreadable], [.unreadable, .unreadable, .unreadable]),
            (.change, .change, [.change, .change, .change], [.change, .change, .change]),
            (.removed, .unreadable, [.removed, .removed, .removed], [.removed, .removed, .removed]),
            (.removed, .change, [.removed, .removed, .removed], [.removed, .removed, .removed]),
            (.taken, .taken, nil, nil), (.taken, .older, nil, nil), (.older, .older, nil, nil),
            (.taken, .removed, nil, nil), (.older, .removed, nil, nil), (.removed, .removed, nil, nil)
        ]
        let kinds = Kind.allCases.filter { $0 != .none }
        #expect(Set(table.map { Set([$0.one, $0.other]) }).count == table.count && table.count == kinds.count * (kinds.count + 1) / 2)
        for row in table {
            for (index, revision) in [1, 2, 3].enumerated() {
                for (stands, expected) in [(true, row.jobStands), (false, row.noJob)] {
                    // Whichever was written first.
                    for offset in [-60.0, 0, 60] {
                        let one = try #require(made(row.one, revision, at: offset, job: "a")), other = try #require(made(row.other, 2, at: 0, job: "b"))
                        let what: Comment = "\(row.one.rawValue) \(revision), \(row.other.rawValue) 2, \(stands), \(offset)"
                        let result = CrewReceipt.combined(one, other, jobStands: stands)
                        #expect(result == CrewReceipt.combined(other, one, jobStands: stands), what)
                        #expect(result?.problem == expected.flatMap { made($0[index], 2, at: 0, job: "")?.problem }, what)
                        guard let result else { continue }
                        #expect(result.revision == max(revision, 2), what)
                        #expect(result.serviceRecordID.isEmpty == result.isRemoved, what)
                        #expect([one, other].map(\.serviceRecordID).contains(result.serviceRecordID), what)
                        // Heard again, it stays as it is. (nil: neither is broken any more.)
                        #expect(CrewReceipt.combined(result, one, jobStands: stands) ?? result == result, what)
                        #expect(CrewReceipt.combined(other, result, jobStands: stands) ?? result == result, what)
                    }
                }
            }
        }
    }

    /// With none here, iCloud's is taken as it is; and a passed stop's names no
    /// job, so nothing is made up for it.
    @Test func aReceiptAloneOrOfAPassNamesNoJob() throws {
        for kind in Kind.allCases {
            guard let theirs = made(kind, 2, at: 0, job: "a") else { continue }
            var state = CrewSyncState()
            state.hear(theirs, systemFields: Data([1]), isOwners: true, mayRewrite: false, jobIsHere: false)
            #expect(try CrewReceipt(record: try #require(state.receipts["report-r-s"]).receipt.record) == theirs)
        }
        let pass = try #require(made(.taken, 1, at: 0, job: "")), broken = try #require(made(.unreadable, 2, at: 0, job: ""))
        #expect(CrewReceipt.combined(pass, broken, jobStands: true) == broken)
        // One not sent yet still goes, over a pass or an earlier dismissal.
        for theirs in [pass, try #require(made(.unreadable, 1, at: 0, job: ""))] {
            var state = CrewSyncState()
            state.noteRemoved(CrewRemoval(name: "report-r-s", operatorID: "op", revision: 2), isUnreadable: true, at: broken.importedAt)
            state.hear(theirs, systemFields: Data([1]), isOwners: true, mayRewrite: false, jobIsHere: false)
            let kept = try #require(state.receipts["report-r-s"])
            #expect(kept.isUnreadable && kept.revision == 2 && kept.isWaiting)
        }
    }

    /// The device that made the job is lost, and two others have its receipt
    /// alone: once one of them has said that nothing is there, both do.
    @Test(arguments: [CrewReceipt.changeUnreadable, ""])
    func aReceiptAloneIsNotAJob(_ problem: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName
        func hear(_ problem: String, _ revision: Int) {
            fetch([Self.fromOwner(CrewReceipt(reportID: name, importedAt: crew.start, serviceRecordID: problem == "unreadable" ? "" : "lost",
                                              problem: problem, revision: revision))], crew)
        }
        // This one had only the receipt, and hears the other's.
        hear("", 1)
        hear(CrewReceipt.unreadable, 2)
        #expect(kept(name, crew)?.isUnreadable == true && kept(name, crew)?.isWaiting == false)
        // And this one said so, and hears the other's.
        hear(problem, problem.isEmpty ? 1 : 2)
        #expect(kept(name, crew)?.isUnreadable == true && kept(name, crew)?.isWaiting == false)
    }

    /// Deleted on one device, and a version dismissed on another that hadn't
    /// heard: it is deleted on both, and a version that reads is asked about.
    @Test(arguments: [CrewReceipt.changeUnreadable, CrewReceipt.unreadable])
    func aDeleteIsNotLostToAVersionThatCanNotBeRead(_ problem: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let stop = UUID(), report = crew.report(stop: stop), name = report.recordName
        await crew.arrive([report])
        try await deleteJob(crew)
        try #require(kept(name, crew)?.isRemoved == true && kept(name, crew)?.isWaiting == true)
        fetch([Self.fromOwner(CrewReceipt(reportID: name, importedAt: crew.start + 60, serviceRecordID: problem == CrewReceipt.unreadable ? "" : "x",
                                          problem: problem, revision: 2))], crew)
        let after = try #require(kept(name, crew))
        #expect(after.isRemoved && !after.isUnreadable && after.revision == 2 && after.isWaiting)
        await crew.arrive([crew.report(stop: stop) { $0.revision = 3 }])
        #expect(try crew.jobs().isEmpty && crew.holds == [.changedAfterDelete])
    }

    // MARK: Received, and not here

    /// Listed three days on, if the business's records have come since, and
    /// made only when asked for, from iCloud's copy if this device has none.
    @Test(arguments: [true, false])
    func aReceivedJobThatIsntHereWaits(_ hasReport: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), name = report.recordName, received = crew.start + 1_000
        crew.harness.now = received
        crew.sync.ownImportSucceeded()
        fetch([Self.fromOwner(receipt(name, at: received))], crew)
        if hasReport { await crew.arrive([report]) }
        crew.harness.now = received + 3 * 86_400
        await crew.sync.publishNow()
        #expect(try crew.jobs().isEmpty && crew.sync.missingReports.isEmpty)
        #expect(crew.holds == (hasReport ? [.receivedElsewhere] : []))
        crew.harness.now = received + 3 * 86_400 - 1
        crew.sync.ownImportSucceeded()
        #expect(crew.sync.missingReports.isEmpty)
        crew.harness.now = received + 3 * 86_400
        #expect(crew.sync.missingReports == [name])
        await crew.sync.publishNow()
        #expect(try crew.jobs().isEmpty)

        let engine = try #require(crew.harness.engine)
        if !hasReport {
            #expect(await !crew.sync.addToLog(report: name))   // iCloud can't be asked
            engine.answer = CrewRecordsAgain(records: [
                CrewCloudRecordTests.Saved.make(report.record, by: "_mike", changedBy: "_mike", at: crew.start + 700)
            ])
            crew.sync.handle(.didFetch)
        }
        #expect(await crew.sync.addToLog(report: name))
        #expect(try crew.job().performedByName == "Mike" && crew.sync.missingReports.isEmpty)
        #expect(engine.asked.count == (hasReport ? 0 : 2))
    }

    /// Don't Add: deleted, for every device. And one iCloud has no report of
    /// any more isn't listed: there is nothing to add.
    @Test func aMissingJobCanBeLeftOut() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let one = crew.report().recordName, other = crew.report(), later = crew.start + 4 * 86_400
        fetch([Self.fromOwner(receipt(one)), Self.fromOwner(receipt(other.recordName))], crew)
        crew.harness.now = later
        crew.sync.ownImportSucceeded()
        #expect(crew.sync.missingReports.count == 2)
        fetch([], deleted: [deletion(one, .stopReport)], crew)
        #expect(crew.sync.missingReports == [other.recordName])
        crew.sync.dontAdd(report: other.recordName)
        #expect(crew.sync.missingReports.isEmpty && kept(other.recordName, crew)?.isRemoved == true)
        #expect(queued(crew) == ["receipt-" + other.recordName])
    }

    /// Its job comes from the other device: the wait is over.
    @Test func theOtherDevicesJobEndsTheWait() async throws {
        let crew = try await Crew(), other = try await Crew()
        defer { crew.finish(); other.finish() }
        let report = crew.report()
        fetch([Self.fromOwner(receipt(report.recordName))], crew)
        await crew.arrive([report])
        #expect(crew.holds == [.receivedElsewhere])
        await other.arrive([report])
        let context = crew.fresh(), theirs = ServiceRecord(operatorID: "op", sourceKey: "", source: .route)
        ServiceRecord.Fields(of: try other.job()).restore(to: theirs)
        context.insert(theirs)
        try context.save()
        crew.sync.ownImportSucceeded()
        await crew.sync.publishNow()
        #expect(try crew.jobs().count == 1 && crew.reportsHere.isEmpty && crew.sync.heldReports.isEmpty)
    }

    // MARK: Photos

    /// The receipt that says so is all another device, or a new phone, has to
    /// go by, whichever of the two iCloud brings first.
    @Test(arguments: [true, false])
    func aDeletedPhotoStaysDeletedOnAnotherDevice(_ receiptFirst: Bool) async throws {
        let crew = try await Crew(), other = try await Crew()
        defer { crew.finish(); other.finish() }
        let report = crew.report(), one = photo(of: report, crew), next = photo(of: report, crew)
        await crew.arrive([report])
        try await arrive(one, crew)
        let undo = UndoCenter(sleep: nil, announce: { _ in }), context = crew.fresh()
        undo.configure(context: context)
        undo.delete(try #require(try context.fetch(FetchDescriptor<StopPhoto>()).first))
        await crew.sync.publishNow()
        #expect(crew.harness.saved().removals.isEmpty && kept(one.recordName, crew) == nil)   // Undo is still offered
        undo.end()
        await crew.sync.publishNow()
        #expect(try photos(crew).isEmpty && queued(crew).contains("receipt-" + one.recordName))
        let sent = try #require(crew.sync.record(named: "receipt-" + one.recordName).flatMap { CrewCloudRecord.crewRecord(from: $0)?.record })
        let removal = Self.fromOwner(try CrewReceipt(record: sent))

        if receiptFirst { fetch([removal], other) }
        // Its report comes last: the photo waits for it meanwhile.
        try await arrive(one, other)
        if !receiptFirst { fetch([removal], other) }
        await other.arrive([report])
        try await arrive(next, other)
        #expect(try photos(other).map(\.id.uuidString) == [next.photoID] && other.sync.heldPhotos.isEmpty)
        #expect(other.harness.files.photoNames(for: "op").isEmpty)
    }

    /// A late photo of a report that has left iCloud, deleted by the owner: a
    /// receipt says so all the same, or another device would take it in.
    @Test func aDeletedPhotoIsToldOfOnceItsReportHasGone() async throws {
        let crew = try await Crew(), other = try await Crew()
        defer { crew.finish(); other.finish() }
        let report = crew.report(), late = photo(of: report, crew)
        await crew.arrive([report])
        await other.arrive([report])
        for device in [crew, other] { fetch([], deleted: [deletion(report.recordName, .stopReport)], device) }
        try await arrive(late, crew)
        let context = crew.fresh(), one = try #require(try context.fetch(FetchDescriptor<StopPhoto>()).first)
        CrewRemovals.note([one], in: context)
        context.delete(one)
        try context.save()
        await crew.sync.publishNow()
        #expect(kept(late.recordName, crew)?.isRemoved == true && queued(crew).contains("receipt-" + late.recordName))
        let sent = try #require(crew.sync.record(named: "receipt-" + late.recordName).flatMap { CrewCloudRecord.crewRecord(from: $0)?.record })
        fetch([Self.fromOwner(try CrewReceipt(record: sent))], other)
        try await arrive(late, other)
        #expect(try photos(other).isEmpty && other.sync.heldPhotos.isEmpty)
    }

    /// A photo of a job the owner deleted goes to that client's gallery, on
    /// any device that had the report. With the client gone too, it is listed.
    @Test(arguments: [true, false])
    func aLatePhotoOfADeletedJobGoesToTheGallery(_ hasClient: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), late = photo(of: report, crew)
        fetch([Self.fromOwner(receipt(report.recordName, removed: true))], crew)
        await crew.arrive([report])
        if !hasClient { ClientRemoval.delete(crew.pat, keepingRecords: false, in: crew.harness.context) }
        try await arrive(late, crew)
        #expect(try photos(crew).map(\.clientID) == (hasClient ? [crew.pat.id.uuidString] : []))
        #expect(try photos(crew).allSatisfy { $0.recordID.isEmpty && $0.checkID.isEmpty && $0.crewReportID == report.recordName })
        #expect(crew.sync.heldPhotos.map(\.hold) == (hasClient ? [] : [.waitingForReport]) && crew.sync.heldReports.isEmpty)
        #expect(try !CrewPhotos.settle(in: crew.fresh()))
    }

    // MARK: Erased, and what can't be read

    /// Delete Everything: no job is made of what was here or still comes, and
    /// nothing is written down again.
    @Test func nothingComesBackAfterDeleteEverything() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.harness.ownImportSucceeded = false
        let waiting = crew.report { $0.clientID = UUID().uuidString }
        await crew.arrive([waiting, crew.report()])
        try #require(crew.reportsHere.count == 1 && crew.harness.saved().receipts.count == 1)
        try await crew.sync.deleteZone()
        crew.harness.ownImportSucceeded = true
        crew.sync.ownImportSucceeded()
        await crew.sync.publishNow()
        #expect(try crew.jobs().count == 1)   // the eraser's to delete, and no more
        let context = crew.fresh()
        ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
        try context.save()
        try crew.sync.eraseLocalState()
        await crew.arrive([waiting])
        #expect(try crew.jobs().isEmpty && crew.sync.received.isEmpty && !crew.harness.files.hasAny)
        #expect(crew.harness.engine?.deleteZoneCalls == 1)
    }

    /// The zone is gone and the file that names the waiting pictures can't be
    /// read: sharing again keeps both, also at the next launch.
    @Test func sharingAgainKeepsAStateThatCantBeRead() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let files = crew.harness.files, name = photo(of: crew.report(), crew).recordName, garbage = Data("{\"inbox\": 1".utf8)
        try FileManager.default.createDirectory(at: files.photosFolder(for: "op"), withIntermediateDirectories: true)
        try TestPicture.data(width: 40, height: 20).write(to: files.photosFolder(for: "op").appending(path: name))
        try garbage.write(to: files.stateFile(for: "op"))
        await crew.relaunch()
        await crew.sync.startSharing()
        crew.sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        await crew.arrive([])
        await crew.relaunch()
        await crew.arrive([])
        #expect(files.photoNames(for: "op") == [name] && crew.harness.saved().zoneSaved)
        let aside = try FileManager.default.contentsOfDirectory(at: files.folder(for: "op"), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("state-unreadable") }
        #expect(try aside.map { try Data(contentsOf: $0) } == [garbage])
    }

    /// The file couldn't be read when the business signed in, and can be by the
    /// next pass, or by the owner's next delete: it is the state, not the blank
    /// one, and what was waiting in it still goes.
    @Test(arguments: [false, true])
    func aStateThatCouldntBeReadForAMomentIsKept(_ deletesFirst: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report(), other = crew.report(after: 30), waits = crew.report(after: 60) { $0.clientID = UUID().uuidString }
        crew.harness.ownImportSucceeded = false
        await crew.arrive([report, other, waits])
        let before = crew.harness.saved()
        try #require(before.receipts.count == 2 && before.inbox[waits.recordName] != nil)
        try lock(crew.harness.files.stateFile(for: "op"), 0o000)
        crew.sync = crew.harness.makeSync()
        #expect(crew.sync.received.isEmpty)
        try lock(crew.harness.files.stateFile(for: "op"), 0o600)
        if deletesFirst {
            let context = crew.fresh()
            ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first { $0.crewReportID == other.recordName }), in: context)
            #expect(crew.harness.saved().removals.keys.sorted() == [other.recordName])
            #expect(crew.harness.saved().receipts == before.receipts && crew.harness.saved().inbox == before.inbox)
            try context.save()
        }
        await crew.sync.publishNow()
        #expect(kept(report.recordName, crew) == before.receipts[report.recordName] && crew.reportsHere == [waits.recordName])
        #expect(kept(other.recordName, crew)?.isRemoved == deletesFirst)
        #expect(Set(queued(crew)) == ["receipt-" + report.recordName, "receipt-" + other.recordName])
        #expect(try asides(crew).isEmpty && crew.harness.engine?.looks == 0)
    }

    /// Nor could a new one be written, and the engine started on the blank one:
    /// it starts again from what the file knows, with what came meanwhile and
    /// what the owner deleted, whether or not a pass has settled that.
    @Test(arguments: [false, true])
    func anEngineStartedWithoutTheStateStartsAgain(_ isSettled: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let files = crew.harness.files, file = files.stateFile(for: "op"), folder = files.folder(for: "op")
        await crew.arrive([crew.report()])
        crew.sync.handle(.stateUpdate(Data("before".utf8)))
        let before = crew.harness.saved()
        try lock(file, 0o000)
        try lock(folder, 0o500)
        defer { try? lock(folder, 0o700) }
        crew.harness.look = .zone(business: nil)
        crew.harness.ownImportSucceeded = false
        await crew.relaunch()
        let late = crew.report(after: 30), job = try crew.job()
        try #require(crew.harness.engine?.startedWith == [nil])
        ClientRemoval.delete(crew.pat, keepingRecords: false, in: crew.harness.context)
        fetch([CrewCloudRecordTests.Saved.make(late.record, by: "_mike", changedBy: "_mike", at: crew.start + 700)], crew)
        #expect(crew.reportsHere == [late.recordName])
        if isSettled { await crew.sync.publishNow() }
        try lock(folder, 0o700)
        try lock(file, 0o600)
        crew.sync.handle(.stateUpdate(Data("after".utf8)))
        #expect(crew.harness.engine?.stops == 1 && crew.reportsHere == [late.recordName])
        #expect(crew.harness.saved().inbox[late.recordName] != nil && crew.harness.saved().removals.isEmpty == isSettled)
        await crew.sync.publishNow()
        #expect(crew.harness.engine?.startedWith == [Data("before".utf8)] && crew.harness.saved().zoneSaved)
        #expect(kept(job.crewReportID, crew)?.isRemoved == true && crew.harness.saved().sent.keys.contains(CrewBusiness.recordName))
        #expect(before.receipts.count == crew.harness.saved().receipts.count)
        #expect(queued(crew) == ["receipt-" + job.crewReportID] && kept(job.crewReportID, crew)?.isWaiting == true)
        #expect(try asides(crew).isEmpty)
    }

    /// What crew sent while the file couldn't be read is still here once it can
    /// be, also when the first thing heard then is that the zone is gone. Not a
    /// photo taken in before, and no second job of one another device has.
    @Test(arguments: [false, true])
    func whatCameWithoutTheStateIsKept(_ zoneGoes: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let files = crew.harness.files, file = files.stateFile(for: "op"), folder = files.folder(for: "op")
        let waits = crew.report { $0.clientID = UUID().uuidString }, elsewhere = crew.report(after: 30), newer = crew.report(after: 60)
        let old = photo(of: waits, crew), new = photo(of: waits, crew), oldSeen = photo(of: waits, crew), newSeen = photo(of: waits, crew)
        let picture = files.root.appending(path: "incoming.jpg")
        try TestPicture.data(width: 40, height: 20).write(to: picture)
        try FileManager.default.createDirectory(at: files.photosFolder(for: "op"), withIntermediateDirectories: true)
        var before = crew.harness.saved()
        before.photosTaken = [old.recordName, oldSeen.recordName]
        try files.save(before, for: "op")
        try lock(file, 0o000)
        try lock(folder, 0o500)
        defer { try? lock(folder, 0o700) }
        crew.harness.look = .zone(business: nil)
        crew.harness.ownImportSucceeded = false
        await crew.relaunch()
        let later = CrewCloudRecordTests.Saved.make(newer.record, by: "_mike", changedBy: "_mike", at: crew.start + 700)
        later["format"] = 2
        fetch([Self.fromOwner(receipt(elsewhere.recordName)), later], crew)
        await crew.arrive([waits, elsewhere])
        #expect(Set(crew.reportsHere) == [waits.recordName, elsewhere.recordName] && crew.sync.unread.map(\.name) == [newer.recordName])
        // Two whose picture didn't come, and two whose picture did.
        fetch([old, new].map { CrewCloudRecord.ckRecord(from: $0.record, zoneID: CrewCloudRecordTests.zone) }, crew)
        fetch([oldSeen, newSeen].map { CrewCloudRecord.ckRecord(from: $0.record, zoneID: CrewCloudRecordTests.zone, imageFile: picture) }, crew)
        #expect(crew.sync.received.filter { $0.type == "CrewPhoto" }.count == 2)
        #expect(Set(crew.sync.unread.map(\.name)) == [newer.recordName, old.recordName, new.recordName])

        try lock(folder, 0o700)
        try lock(file, 0o600)
        crew.sync.handle(zoneGoes ? .zoneDeleted(zoneName: CrewSync.zoneName) : .stateUpdate(Data("after".utf8)))
        let here = Set(crew.harness.saved().inbox.values.map(\.stored).filter { $0.type != "CrewRun" }.map(\.name))
        #expect(here == [waits.recordName, elsewhere.recordName, newSeen.recordName])
        #expect(Set(crew.harness.saved().unread.keys) == (zoneGoes ? [] : [newer.recordName, new.recordName]))
        #expect(kept(elsewhere.recordName, crew)?.isRemoved == false)
        #expect(crew.sync.status == (zoneGoes ? .problem(.zoneDeleted) : .idle))
        await crew.sync.publishNow()
        #expect(try crew.jobs().isEmpty)
    }

    /// iCloud's older delete, heard on the blank state, doesn't undo what the
    /// file says the owner asked for since. A delete of a later version counts.
    @Test func anOlderDeleteDoesntUndoALaterAnswer() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let files = crew.harness.files, file = files.stateFile(for: "op"), folder = files.folder(for: "op")
        let asked = crew.report().recordName, again = crew.report(after: 30).recordName
        var before = crew.harness.saved()
        var answer = CrewKeptReceipt(receipt(asked, at: crew.start + 2_000), isWaiting: true)
        answer.isAskedFor = true
        before.receipts = [asked: answer, again: CrewKeptReceipt(receipt(again, 1, removed: true, at: crew.start))]
        try files.save(before, for: "op")
        try lock(file, 0o000)
        try lock(folder, 0o500)
        defer { try? lock(folder, 0o700) }
        crew.harness.look = .zone(business: nil)
        await crew.relaunch()
        fetch([Self.fromOwner(receipt(asked, removed: true, at: crew.start + 1_000)),
               Self.fromOwner(receipt(again, 2, removed: true, at: crew.start + 1_000))], crew)
        try lock(folder, 0o700)
        try lock(file, 0o600)
        await crew.sync.publishNow()
        #expect(kept(asked, crew) == answer)
        #expect(kept(again, crew)?.isRemoved == true && kept(again, crew)?.revision == 2)
    }

    /// Stop Sharing with the file readable only by then: the zone it says is
    /// there is the one just deleted, by this owner.
    @Test func stopSharingReadsTheStateFirst() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let file = crew.harness.files.stateFile(for: "op")
        await crew.arrive([crew.report()])
        try lock(file, 0o000)
        crew.sync = crew.harness.makeSync()
        try lock(file, 0o600)
        try await crew.sync.stopSharing()
        #expect(crew.sync.status == .notSetUp && !crew.sync.knowsZone && !crew.harness.saved().zoneSaved)
        await crew.sync.publishNow()
        #expect(crew.sync.status == .notSetUp && crew.harness.engine?.startedWith.count == 1)
        #expect(crew.harness.engine?.deleteZoneCalls == 1)
    }

    /// The state was set aside, and can be read by the time the zone is found:
    /// what the owner deleted by it stays deleted, settled or not.
    @Test func aStateSetAsideStillSaysWhatWasDeleted() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let files = crew.harness.files, file = files.stateFile(for: "op")
        let settled = crew.report(), pending = crew.report(after: 30)
        await crew.arrive([settled])
        try await deleteJob(crew)
        await crew.arrive([pending])
        let context = crew.fresh()
        ServiceLog.deleteRecord(try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first), in: context)
        try context.save()
        try #require(crew.harness.saved().removals.keys.sorted() == [pending.recordName])
        try lock(file, 0o000)
        crew.harness.look = .couldNotAsk
        crew.sync = crew.harness.makeSync()
        await crew.sync.startSharing()
        let aside = try #require(try asides(crew).first)
        try lock(files.folder(for: "op").appending(path: aside), 0o600)
        crew.harness.look = .zone(business: nil)
        await crew.relaunch()
        #expect(try asides(crew).isEmpty)
        #expect(Set(queued(crew)) == ["receipt-" + settled.recordName, "receipt-" + pending.recordName])
        await crew.arrive([settled, pending])
        #expect(try crew.jobs().isEmpty && crew.reportsHere.isEmpty)
        #expect(kept(settled.recordName, crew)?.isRemoved == true && kept(pending.recordName, crew)?.isRemoved == true)
    }

    private func lock(_ file: URL, _ permissions: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
    }
    private func asides(_ crew: Crew) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: crew.harness.files.folder(for: "op").path).filter { $0.hasPrefix("state-unreadable") }
    }

    @Test func aStateFromBeforeReceiptsLoads() throws {
        let state = try JSONDecoder().decode(CrewSyncState.self, from: Data(#"{"zoneSaved": true}"#.utf8))
        #expect(state.zoneSaved && state.receipts.isEmpty && state.removals.isEmpty)
    }

    // MARK: Wording

    @Test func deletingAJobSaysWhatItsHelperSees() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.harness.now = crew.start
        await crew.arrive([crew.report()])
        let job = try crew.job()
        // Not while the receipt is still to go.
        #expect(!crew.sync.hasReceipt(for: job))
        iCloudSaves(crew)
        #expect(CrewRemovals.deleteLine(for: job, hasReceipt: crew.sync.hasReceipt(for: job)) == "Mike still sees it as received.")
        // The helper's phone has dropped it a week on.
        crew.harness.now = crew.start + 7 * 86_400
        #expect(crew.sync.hasReceipt(for: job))
        crew.harness.now = crew.start + 8 * 86_400
        #expect(!crew.sync.hasReceipt(for: job))
        crew.harness.now = crew.start
        // A later one that is still to go, and one iCloud no longer has: its
        // zone is gone.
        var state = crew.harness.saved()
        state.receipts[job.crewReportID]?.isWaiting = true
        try crew.harness.files.save(state, for: "op")
        #expect(!crew.harness.makeSync().hasReceipt(for: job))
        state.receipts[job.crewReportID]?.isWaiting = false
        state.receipts[job.crewReportID]?.systemFields = nil
        try crew.harness.files.save(state, for: "op")
        #expect(!crew.harness.makeSync().hasReceipt(for: job))
        #expect(CrewRemovals.deleteLine(for: job, hasReceipt: false) == nil)
        let own = ServiceRecord(operatorID: "op", sourceKey: "k", source: .route)
        #expect(!crew.sync.hasReceipt(for: own) && CrewRemovals.deleteLine(for: own, hasReceipt: true) == nil)
    }
}
