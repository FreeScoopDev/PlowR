import CloudKit
import Foundation
import OSLog
import SwiftData

/// Why a helper's report isn't in the business's records yet. It stays on this
/// phone, listed (`CrewSync.heldReports`), and is looked at again at the next
/// import: none is ever dropped for one of these.
nonisolated enum CrewReportHold: Equatable {
    /// Its client isn't here, and iCloud may still bring them.
    case waitingForClient
    /// Its run isn't here, and this fetch may still bring it.
    case waitingForRun
    /// The fetch that brought it was cut short, and may still bring the receipt
    /// that says the owner deleted what was made of it.
    case waitingForReceipt
    /// It doesn't say which run and stop it is of, or when: no job can be
    /// made from it without guessing.
    case unusable
    /// A stop with no client, and nothing entered: done, and nothing to log.
    case nothingEntered
    /// Below trigger, or couldn't be serviced, at a stop with no client (any
    /// more): there is nobody to keep that with.
    case passed
    /// What it makes couldn't be saved.
    case notSaved
    /// The business has it, says its receipt, and it isn't here: on its way from
    /// another of their devices, or lost. Never made again unless the owner asks.
    case receivedElsewhere
    /// The owner deleted what was made of it, and the helper has changed it since.
    case changedAfterDelete
}

nonisolated struct CrewHeldReport: Equatable {
    /// The report's record name.
    var name: String
    var hold: CrewReportHold
    /// Saves that failed in a row.
    var failures = 0
}

/// What an arriving report is to the log. It reads and writes no database, so
/// every case is tested.
enum CrewImportRules {
    enum Decision: Equatable {
        case makeJob
        /// The job has this version, or a newer one, or what was made of the
        /// stop when it was passed has a newer one.
        case alreadyIn
        /// The job is of an earlier version.
        case changeJob
        /// The stop was passed: its check or missed stop is made, or replaced.
        case makePass
        case hold(CrewReportHold)
    }

    /// What its receipt says of a report.
    enum Receipt: Equatable {
        /// There is none, or the owner has asked for the report all the same.
        case none
        /// The business has it.
        case taken
        /// The owner deleted what was made of it, up to this version.
        case removed(Int)
        /// The owner dismissed it as one that couldn't be read, up to this version.
        /// It says nothing of a version that can be.
        case unreadable(Int)
    }

    /// `jobRevision`: the version its job was made from, the earliest of its
    /// copies'; nil with no job. `passRevision`: the latest its check or missed
    /// stop was made from; 0 with none, or one that doesn't say. This report
    /// may have waited here while another device took a later version in.
    /// A receipt with neither (`hasPass`) is for something that isn't here.
    static func decide(_ report: CrewStopReport, jobRevision: Int?, passRevision: Int = 0, hasPass: Bool = false,
                       receipt: Receipt = .none) -> Decision {
        // Before a job that is here: its delete may not have come yet.
        if case .removed(let revision) = receipt { return report.revision > revision ? .hold(.changedAfterDelete) : .alreadyIn }
        // Asked first: the owner may have added the job.
        if case .unreadable(let revision) = receipt, report.revision > revision, jobRevision == nil, !hasPass { return .hold(.changedAfterDelete) }
        if receipt == .taken, jobRevision == nil, !hasPass { return .hold(.receivedElsewhere) }
        if let jobRevision { return report.revision > jobRevision ? .changeJob : .alreadyIn }
        if report.revision < passRevision { return .alreadyIn }
        guard report.outcome == .done else { return report.clientID.isEmpty ? .hold(.passed) : .makePass }
        return report.clientID.isEmpty && report.saysNothing ? .hold(.nothingEntered) : .makeJob
    }

    /// Nothing can be made of it: it doesn't say which stop, or when.
    static func isUnusable(_ report: CrewStopReport) -> Bool {
        UUID(uuidString: report.runID) == nil || UUID(uuidString: report.stopID) == nil || report.finishedAt == nil
            || report.outcome == .done && report.startedAt == nil
    }

    /// The performer's name when nobody's is known.
    nonisolated static let unnamedHelper = "A helper"

    /// Who did it. The ID is iCloud's word for who made the record, and the
    /// report's `memberID` is never read. The name: as the share last had it
    /// for that ID, else what their phone wrote. Both empty for a record made
    /// with the business's own account.
    static func performer(of report: CrewStopReport, origin: CrewRecordOrigin,
                          names: [String: String]) -> (id: String, name: String) {
        let id = origin.createdBy ?? ""
        if id == CKCurrentUserDefaultName { return ("", "") }
        let known = (id.isEmpty ? nil : names[id]) ?? report.memberName
        let name = known.trimmingCharacters(in: .whitespacesAndNewlines)
        return (id, name.isEmpty ? unnamedHelper : name)
    }

    /// Someone else changed it after it was made. Every helper can write to
    /// the zone, and this is the only sign of it.
    static func isByAnotherHand(_ origin: CrewRecordOrigin) -> Bool {
        guard let maker = origin.createdBy, let changer = origin.changedBy else { return false }
        return maker != changer
    }

    /// The helper's phone may have the wrong time: it says the work was
    /// finished well after iCloud had the report, or over a week before.
    static func isClockDoubtful(finishedAt: Date?, savedAt: Date?) -> Bool {
        guard let finishedAt, let savedAt else { return false }
        let early = finishedAt.timeIntervalSince(savedAt)
        return early > 600 || early < -7 * 86_400
    }

    /// What was done, as lines at the business's own prices today, for the
    /// place with `zones`: a report never carries a price, and nothing a
    /// helper sends can set one. What the catalog can't price
    /// (`InvoiceLines.recordedPrice`) needs one. An amount is part of the
    /// name, as typed, so it is seen wherever the line is.
    static func lines(of report: CrewStopReport, catalog: [ServiceItem], zones: [InvoiceLines.Zone],
                      locale: Locale = .current) -> [ServiceRecord.Line] {
        let items = Dictionary(catalog.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        func text(_ list: [String], _ index: Int) -> String {
            list.indices.contains(index) ? list[index].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
        let services = report.completedServiceIDs.enumerated().map { index, id in
            let item = items[id], amount = text(report.quantities, index)
            let name = [item?.name ?? "", text(report.serviceNames, index)].first { !$0.isEmpty }
                ?? "A service no longer on your list"
            let price = item.flatMap {
                InvoiceLines.recordedPrice(unitType: $0.unitType, pricePerUnit: $0.pricePerUnit, zones: zones,
                                           amount: DecimalText.number(amount, locale: locale))
            }
            let shown = amount.isEmpty ? name : "\(name) (\(counted(amount, of: item, locale: locale)))"
            return ServiceRecord.Line(serviceID: id, name: shown, unitType: item?.unitType ?? "flat", price: price ?? 0,
                                      needsPrice: price == nil ? true : nil, quantity: amount.isEmpty ? nil : amount)
        }
        let typed = report.customItemNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return services + typed.map {
            ServiceRecord.Line(serviceID: "", name: $0, unitType: "flat", price: 0, needsPrice: true)
        }
    }

    /// "3 bags"; "a few", which isn't a number, as typed.
    private static func counted(_ amount: String, of item: ServiceItem?, locale: Locale) -> String {
        guard let item, item.unitType == "perUnit", DecimalText.number(amount, locale: locale) != nil else { return amount }
        let unit = item.unitLabel.trimmingCharacters(in: .whitespaces)
        return "\(amount) \(unit.isEmpty ? "units" : unit)"
    }

    /// Whether the client's totals already have work that finished at
    /// `finishedAt`: another of the owner's devices took this report in, and
    /// the client has come from it before the job has. Only that work can have
    /// left this very moment as the last service.
    static func isCounted(finishedAt: Date, lastServiceDate: Date?) -> Bool {
        lastServiceDate.map { abs($0.timeIntervalSince(finishedAt)) < 0.01 } ?? false
    }

    /// Those of `lines` that `job` doesn't show: a service it doesn't have, or
    /// not with that amount (a visit's usual services never have one).
    static func missing(_ lines: [ServiceRecord.Line], from job: [ServiceRecord.Line]) -> [ServiceRecord.Line] {
        lines.filter { line in
            !job.contains { line.serviceID.isEmpty ? $0.name == line.name : $0.serviceID == line.serviceID && $0.quantity == line.quantity }
        }
    }
}

nonisolated extension CrewStopReport {
    /// Done, with no service, nothing typed, and no note.
    var saysNothing: Bool {
        completedServiceIDs.isEmpty
            && (customItemNames + [notes]).allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// Makes the Service Log job of a helper's done report, by the same rules as
/// the business's own Done (`StopWork`), and at most one per report however
/// often it arrives. A later version changes that job (`CrewJobChange`). A stop
/// they passed is a `TriggerCheck` or a `MissedStop` instead (`CrewPasses`),
/// until a later version says otherwise.
///
/// Each report has a context of its own, so a save that fails is thrown away
/// whole and never touches a form the owner has open. **Its services are priced
/// from the business's catalog**, and one the catalog can't price keeps the job
/// off every bill until the owner has (`ServiceLog.BillingStatus.needsPrice`).
@MainActor
struct CrewImporter {
    let container: ModelContainer
    let operatorID: String
    /// The app's own iCloud import has succeeded: a client not here is gone.
    var clientsAreHere: Bool
    /// A fetch has ended, and the zone's last result wasn't a failure (or
    /// there is no zone): a run not here isn't coming with its report.
    var runsAreHere: Bool
    /// The share's names by iCloud ID (`CrewSyncState.names`).
    var names: [String: String] = [:]
    var calendar: Calendar = .current
    /// What the report's receipt says (`CrewSyncState.receiptState`).
    var receipt = CrewImportRules.Receipt.none
    /// iCloud has handed over all it had: a report with no receipt has none.
    var receiptsAreHere = true
    /// The owner's region, which an amount is read in.
    var locale: Locale = .current
    var save: @MainActor (ModelContext) throws -> Void = { try $0.save() }

    private static let log = Logger(subsystem: "Scoops.PlowR", category: "Crew")

    /// nil: what it makes is in the records, saved, and the report isn't needed here any more.
    func take(_ item: CrewInboxRecord, run: CrewRun?) -> CrewReportHold? {
        guard let report = try? CrewStopReport(record: item.record) else {
            // Dismissed by the owner, here or on another of their devices.
            return isDismissed(item.record.whole("revision") ?? 0) ? nil : .unusable
        }
        // Nor can one that changed since be added, so that isn't asked.
        if case .removed(let revision) = receipt, report.revision > revision, CrewImportRules.isUnusable(report) { return .unusable }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        do {
            let jobs = try jobs(of: report, in: context)
            // A job that doesn't say has this version, unless this one isn't
            // of a job at all.
            let unsaid = report.outcome == .done ? report.revision : report.revision - 1
            // Of two devices' copies, the one that is furthest behind.
            let revision = jobs.compactMap { $0.takenIn?.revision }.min() ?? (jobs.isEmpty ? nil : unsaid)
            let passes = jobs.isEmpty ? try passes(of: report, in: context) : []
            if case .unreadable = receipt, CrewImportRules.isUnusable(report) {
                if jobs.isEmpty && passes.isEmpty { return isDismissed(report.revision) ? nil : .unusable }
                // A change to what is here, and not one to take in.
                if report.revision > revision ?? passes.map(\.revision).max() ?? 0 { return .unusable }
            }
            switch CrewImportRules.decide(report, jobRevision: revision, passRevision: passes.map(\.revision).max() ?? 0,
                                          hasPass: !passes.isEmpty, receipt: receipt) {
            case .hold(let hold):
                return hold
            case .alreadyIn:
                // One that lost whose it is (put back from an older backup).
                guard let job = ServiceLog.oldest(jobs), !jobs.contains(where: { !$0.crewReportID.isEmpty }) else { return nil }
                sign(job, with: report, from: item.origin)
                job.takenIn = CrewTakenIn(report, lines: job.lines)
            case .changeJob:
                if let hold = try change(jobs, to: report, origin: item.origin, in: context) { return hold }
            case .makeJob where !receiptsAreHere, .makePass where !receiptsAreHere:
                return run == nil && !runsAreHere ? .waitingForRun : .waitingForReceipt
            case .makeJob:
                if let hold = try makeJob(from: report, origin: item.origin, run: run, in: context) { return hold }
            case .makePass:
                if let hold = try makePass(from: report, origin: item.origin, run: run, in: context) { return hold }
            }
            try save(context)
            return nil
        } catch {
            Self.log.error("A helper's report couldn't be saved: \(error.localizedDescription, privacy: .public)")
            return .notSaved
        }
    }

    /// Whether the receipt answers for version `revision`, which can't be read.
    private func isDismissed(_ revision: Int) -> Bool {
        switch receipt {
        case .removed(let last), .unreadable(let last): revision <= last
        case .none, .taken: false
        }
    }

    /// What the records, as saved, have of the report: its job's ID, or "" for
    /// a passed stop's check or missed stop. nil: nothing.
    func recordID(ofReport name: String) throws -> String? {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return switch try CrewPhotos.home(ofReport: name, in: context) {
        case .job(let job): job.id.uuidString
        case .pass: ""
        case nil: nil
        }
    }

    /// The jobs made from `report`: by its name, or by its run and stop.
    /// Throws rather than say "none" of a database that can't be read.
    private func jobs(of report: CrewStopReport, in context: ModelContext) throws -> [ServiceRecord] {
        let name = report.recordName
        let named = try context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.crewReportID == name }))
        guard named.isEmpty, let run = UUID(uuidString: report.runID)?.uuidString,
              let stop = UUID(uuidString: report.stopID)?.uuidString else { return named }
        return try context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.runID == run && $0.stopID == stop }))
    }

    private func passes(of report: CrewStopReport, in context: ModelContext) throws -> [CrewPass] {
        guard let run = UUID(uuidString: report.runID), let stop = UUID(uuidString: report.stopID) else { return [] }
        return try CrewPasses.of(run: run, stop: stop, in: context)
    }

    private func makeJob(from report: CrewStopReport, origin: CrewRecordOrigin, run: CrewRun?,
                         in context: ModelContext) throws -> CrewReportHold? {
        guard let runID = UUID(uuidString: report.runID), let stopID = UUID(uuidString: report.stopID),
              let startedAt = report.startedAt, let finishedAt = report.finishedAt else { return .unusable }
        let client = try client(of: report, in: context)
        if client == nil && !report.clientID.isEmpty && !clientsAreHere { return .waitingForClient }
        if run == nil && !runsAreHere { return .waitingForRun }

        let minutes = Double(max(0, report.minutes))
        let work = StopWork(run: runID, stop: stopID, clientID: report.clientID, clientName: client?.name ?? report.clientName,
                            propertyID: report.propertyID, address: report.address, isBillable: client?.isComped != true,
                            routeID: report.routeID, routeName: try routeName(of: report, run: run, in: context), runDay: runDay(run),
                            startedAt: startedAt, finishedAt: finishedAt, minutes: minutes, isHelpers: true)
        let job = ServiceLog.recordStop(work, operatorID: operatorID, in: context, calendar: calendar)
        job.arrivedAt = report.arrivedAt
        job.leftAt = report.leftAt
        if job.notes.isEmpty {
            job.notes = report.notes
        } else if !report.notes.isEmpty {
            job.notes += "\n" + report.notes
        }

        let lines = try lines(of: report, for: client, in: context)
        var taken = CrewTakenIn(report, lines: lines)
        if job.lines.isEmpty {
            if !lines.isEmpty { job.lines = lines }
        } else {
            // Ticked off before the report came: its services and prices stay.
            taken.notApplied = CrewImportRules.missing(lines, from: job.lines)
            taken.keepsVisitsLines = true
        }
        job.takenIn = taken
        sign(job, with: report, from: origin)
        if !taken.notApplied.isEmpty { job.addReviews([CrewReview.changed.rawValue]) }
        pointOut(origin, finishedAt: finishedAt, on: job)
        job.holdBillingIfNeeded()

        // As the business's own Done (`BusinessRecorder`), but work can arrive
        // late: the last service is never moved back.
        if let client, !CrewImportRules.isCounted(finishedAt: finishedAt, lastServiceDate: client.lastServiceDate) {
            client.totalVisits += 1
            client.totalServiceMinutes += minutes
            client.lastServiceDate = max(client.lastServiceDate ?? .distantPast, finishedAt)
        }
        // The stop was passed, and done after all.
        try CrewPasses.replace(passes(of: report, in: context), of: report.recordName, with: .job(job), in: context)
        try CrewTwoPeople.settle(clientID: work.clientID, isAllHere: clientsAreHere, in: context, calendar: calendar)
        return nil
    }

    /// Below trigger makes a check, as the business's own Below Trigger does;
    /// couldn't service, a missed stop. Neither is work: no visit is completed
    /// and none of the client's totals move. What an earlier version made is
    /// changed, or replaced if it was the other of the two.
    /// Of two devices' passes it goes by the one `CrewPasses.settle` keeps.
    private func makePass(from report: CrewStopReport, origin: CrewRecordOrigin, run: CrewRun?,
                          in context: ModelContext) throws -> CrewReportHold? {
        guard let runID = UUID(uuidString: report.runID), let stopID = UUID(uuidString: report.stopID),
              let passedAt = report.finishedAt else { return .unusable }
        let passes = try passes(of: report, in: context), last = CrewPasses.latest(of: passes)
        if passes.count == 1, let last, last.says(report) {
            last.takeRevision(report.revision)
            return nil
        }
        guard let client = try client(of: report, in: context) else { return clientsAreHere ? .passed : .waitingForClient }
        if run == nil && !runsAreHere { return .waitingForRun }

        let placeID = Place.id(of: client, propertyID: report.propertyID)
        let day = calendar.startOfDay(for: ServiceLog.matchDay(report.startedAt ?? passedAt, runDay(run)))
        let routeName = try routeName(of: report, run: run, in: context)
        let performer = CrewImportRules.performer(of: report, origin: origin, names: names)
        let made: CrewPass
        if report.outcome == .belowTrigger {
            let old: TriggerCheck? = if case .check(let check) = last { check } else { nil }
            let check = old ?? TriggerCheck(operatorID: operatorID, clientID: client.id.uuidString, clientName: client.name,
                                            placeID: placeID, day: day)
            check.sourceRaw = "stop"
            check.checkedAt = passedAt
            check.arrivedAt = report.arrivedAt
            check.note = report.notes
            (check.runID, check.stopID, check.routeName) = (runID.uuidString, stopID.uuidString, routeName)
            (check.performedByID, check.performedByName) = performer
            check.crewReportRevision = report.revision
            if old == nil { context.insert(check) }
            made = .check(check)
        } else {
            let old: MissedStop? = if case .missed(let missed) = last { missed } else { nil }
            let missed = old ?? MissedStop(operatorID: operatorID, clientID: client.id.uuidString, clientName: client.name,
                                           placeID: placeID, day: day)
            missed.address = report.address
            missed.reportedAt = passedAt
            missed.arrivedAt = report.arrivedAt
            (missed.reason, missed.note) = (report.cantServiceReason, report.notes)
            (missed.runID, missed.stopID) = (runID.uuidString, stopID.uuidString)
            (missed.routeID, missed.routeName) = (report.routeID, routeName)
            (missed.performedByID, missed.performedByName) = performer
            missed.crewReportRevision = report.revision
            if old == nil { context.insert(missed) }
            made = .missed(missed)
        }
        try CrewPasses.replace(passes.filter { $0.id != made.id }, of: report.recordName, with: .pass(made), in: context)
        return nil
    }

    /// As the run had it, or as the route is called now.
    private func routeName(of report: CrewStopReport, run: CrewRun?, in context: ModelContext) throws -> String {
        if let name = run?.routeName, !name.isEmpty { return name }
        return try context.fetch(FetchDescriptor<PlowRoute>()).first { $0.id.uuidString == report.routeID }?.name ?? ""
    }

    /// A run that doesn't say when it began reads as long ago.
    private func runDay(_ run: CrewRun?) -> Date? {
        run.flatMap { $0.startedAt > .distantPast ? $0.startedAt : nil }
    }

    /// Takes a later version of `report` into its job, and into every copy of
    /// it another device made, each by what that copy had of it. An invoice is
    /// never changed, nor the services, times, or billing of a job on one.
    private func change(_ jobs: [ServiceRecord], to report: CrewStopReport, origin: CrewRecordOrigin,
                        in context: ModelContext) throws -> CrewReportHold? {
        let client = try client(of: report, in: context)
        if client == nil && !report.clientID.isEmpty && !clientsAreHere { return .waitingForClient }
        // Even one that isn't here, which may be on its way: an invoice
        // deleted or voided takes its ID off its jobs.
        let isBilled = jobs.contains { !$0.invoiceID.isEmpty }
        let next = CrewTakenIn(report, lines: try lines(of: report, for: client, in: context))
        var isDoneAgain = false
        for job in jobs where (job.takenIn?.revision ?? -1) < report.revision {
            if job.crewReportID.isEmpty { sign(job, with: report, from: origin) }
            // One that lost what it had of the report: nothing on it can be
            // told from the owner's, so nothing on it is replaced.
            let old = job.takenIn ?? .unknown
            if report.outcome == .done {
                job.takeWork(next, over: old, isBilled: isBilled)
                if let left = report.leftAt { job.leftAt = left }
                if let arrived = report.arrivedAt, !isBilled || job.arrivedAt == nil { job.arrivedAt = arrived }
                if old.passedAs != nil {
                    job.isDoneAgain()
                    isDoneAgain = true
                }
            } else {
                job.takePass(report.outcome, reason: report.cantServiceReason, note: report.notes, revision: report.revision, over: old)
            }
            let isNewTime = report.outcome == .done && !CrewJobChange.isSame(old.finishedAt, report.finishedAt)
            pointOut(origin, finishedAt: isNewTime ? report.finishedAt : nil, on: job)
            if !isBilled { job.holdBillingIfNeeded() }
        }
        if isDoneAgain { ServiceLog.takeVisitAfterPass(for: jobs, in: context, calendar: calendar) }
        try CrewTwoPeople.settle(clientID: report.clientID, isAllHere: clientsAreHere, in: context, calendar: calendar)
        return nil
    }

    private func pointOut(_ origin: CrewRecordOrigin, finishedAt: Date?, on job: ServiceRecord) {
        if CrewImportRules.isByAnotherHand(origin) { job.addReviews([CrewReview.otherHand.rawValue]) }
        if CrewImportRules.isClockDoubtful(finishedAt: finishedAt, savedAt: origin.savedAt) {
            job.addReviews([CrewReview.clock.rawValue])
        }
    }

    private func client(of report: CrewStopReport, in context: ModelContext) throws -> Client? {
        try context.fetch(FetchDescriptor<Client>())
            .first { $0.id.uuidString == report.clientID && $0.operatorID == operatorID }
    }

    /// The report's services at today's prices, measured where the work was: a
    /// place since removed has no area, and never the main one's.
    private func lines(of report: CrewStopReport, for client: Client?, in context: ModelContext) throws -> [ServiceRecord.Line] {
        let catalog = try context.fetch(FetchDescriptor<ServiceItem>()).filter { $0.operatorID == operatorID }
        return CrewImportRules.lines(of: report, catalog: catalog,
                                     zones: client.map { Place.zones(of: $0, propertyID: report.propertyID) } ?? [], locale: locale)
    }

    private func sign(_ job: ServiceRecord, with report: CrewStopReport, from origin: CrewRecordOrigin) {
        let performer = CrewImportRules.performer(of: report, origin: origin, names: names)
        job.performedByID = performer.id
        job.performedByName = performer.name
        job.crewReportID = report.recordName
    }
}

nonisolated extension CrewTakenIn {
    init(_ report: CrewStopReport, lines: [ServiceRecord.Line]) {
        self.init(revision: report.revision, lines: lines, notes: report.notes, startedAt: report.startedAt,
                  finishedAt: report.finishedAt, minutes: Double(max(0, report.minutes)))
    }
}
