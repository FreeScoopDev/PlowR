import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// A helper's done report becomes a job in the business's Service Log: one
/// per report, by the business's own rules, with the helper's name. Driven
/// through `CrewSync` and a fake engine; nothing reaches iCloud.
@MainActor
struct CrewImporterTests {
    /// A business with its zone, and what arrives in it.
    @MainActor
    final class Crew {
        let harness: CrewSyncTests.Harness
        var sync: CrewSync
        let run = UUID(), start = Date(timeIntervalSince1970: 1_800_000_000)
        let pat: Client, mowing: ServiceItem

        init() async throws {
            harness = try CrewSyncTests.Harness()
            try harness.business()
            pat = try #require(try harness.context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
            mowing = try #require(try harness.context.fetch(FetchDescriptor<ServiceItem>()).first)
            try harness.knowZone()
            sync = harness.makeSync()
            await sync.publishNow()
        }

        func finish() { harness.removeFiles() }

        var route: PlowRoute? { try? harness.context.fetch(FetchDescriptor<PlowRoute>()).first }

        func report(stop: UUID = UUID(), after minutes: Double = 0, _ change: (inout CrewStopReport) -> Void = { _ in }) -> CrewStopReport {
            let began = start + minutes * 60
            var report = CrewStopReport(runID: run.uuidString, stopID: stop.uuidString, routeID: route?.id.uuidString ?? "",
                                        clientID: pat.id.uuidString, clientName: "Pat's old name", address: "9 Side Street",
                                        outcome: .done, startedAt: began, finishedAt: began + 600, minutes: 10,
                                        completedServiceIDs: [mowing.id.uuidString], quantities: [""],
                                        serviceNames: ["Mowing"], memberID: "whatever-the-phone-says", memberName: "Mike",
                                        appVersion: "2.2.0", revision: 1)
            change(&report)
            return report
        }

        var theRun: CrewRun {
            CrewRun(runID: run.uuidString, routeID: route?.id.uuidString ?? "gone", routeName: "Monday early", memberID: "x",
                    memberName: "Mike", startedAt: start - 3_600, updatedAt: start)
        }

        /// What a fetch brings, and the pass after it.
        func arrive(_ reports: [CrewStopReport], run: Bool = true, by maker: String = "_mike", changedBy: String? = nil,
                    failed: Bool = false) async {
            var records: [CKRecord] = reports.map {
                CrewCloudRecordTests.Saved.make($0.record, by: maker, changedBy: changedBy ?? maker, at: start + 700)
            }
            if run { records.append(CrewCloudRecordTests.Saved.make(theRun.record, by: maker, changedBy: maker, at: start)) }
            sync.handle(.willFetch)
            sync.handle(.fetched(records: records, deletions: []))
            sync.handle(.zoneFetchEnded(zoneName: CrewSync.zoneName, failed: failed))
            sync.handle(.didFetch)
            await sync.publishNow()
        }

        /// The app opens again on what it had written down.
        func relaunch() async {
            sync = harness.makeSync()
            await sync.publishNow()
        }

        /// Read in a context of its own: what was really saved.
        func jobs() throws -> [ServiceRecord] {
            try fresh().fetch(FetchDescriptor<ServiceRecord>(sortBy: [SortDescriptor(\.performedAt)]))
        }
        func job() throws -> ServiceRecord {
            let jobs = try jobs()
            try #require(jobs.count == 1, "\(jobs.count) jobs")
            return jobs[0]
        }
        func client() throws -> Client {
            try #require(try fresh().fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        }
        private var contexts: [ModelContext] = []
        func fresh() -> ModelContext {
            let context = ModelContext(harness.container)
            context.autosaveEnabled = false
            contexts.append(context)
            return context
        }

        var reportsHere: [String] { sync.received.filter { $0.type == "CrewStopReport" }.map(\.name) }
        var holds: [CrewReportHold] { sync.heldReports.map(\.hold) }

        func visit(at date: Date? = nil, propertyID: String = "", services: [String] = []) throws -> ScheduledVisit {
            let visit = ScheduledVisit(operatorID: "op", clientID: pat.id.uuidString, clientName: pat.name,
                                       clientAddress: pat.address, scheduledDate: date ?? start)
            visit.propertyID = propertyID
            visit.expectedServiceIDs = services
            harness.context.insert(visit)
            try harness.context.save()
            return visit
        }
        func visits() throws -> [ScheduledVisit] {
            try fresh().fetch(FetchDescriptor<ScheduledVisit>(sortBy: [SortDescriptor(\.scheduledDate)]))
        }
    }

    // MARK: One report, one job

    @Test func aDoneReportBecomesOneJob() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let salt = crew.harness.service("Salt")
        salt.unitType = "perUnit"
        salt.unitLabel = "bags"
        try crew.harness.context.save()
        let report = crew.report {
            $0.completedServiceIDs = [crew.mowing.id.uuidString, salt.id.uuidString, "deleted", "unknown"]
            $0.quantities = ["", "3", "a few", ""]
            $0.serviceNames = ["Mowing", "Salt", "Edging", ""]
            $0.customItemNames = ["Raked leaves", " "]
            $0.notes = "Gate was open"
            $0.arrivedAt = crew.start + 60
            $0.leftAt = crew.start + 660
        }
        await crew.arrive([report])

        let job = try crew.job()
        #expect(job.source == .route && job.operatorID == "op")
        #expect(job.clientID == crew.pat.id.uuidString && job.propertyID == crew.pat.id.uuidString)
        #expect(job.clientName == "Pat Doe" && job.propertyAddress == "9 Side Street")
        #expect(job.startedAt == crew.start && job.performedAt == crew.start + 600 && job.minutes == 10)
        #expect(job.arrivedAt == crew.start + 60 && job.leftAt == crew.start + 660)
        #expect(job.runID == report.runID && job.stopID == report.stopID && job.routeID == report.routeID)
        #expect(job.routeName == "Monday early" && job.runDay == crew.start - 3_600)
        #expect(job.sourceKey == "stop:\(report.runID):\(report.stopID)")
        #expect(job.notes == "Gate was open")
        #expect(job.performedByID == "_mike" && job.performedByName == "Mike")
        #expect(job.crewReportID == report.recordName && job.crewReviews.isEmpty)
        #expect(job.lines.map(\.name) == ["Mowing", "Salt (3 bags)", "Edging (a few)", "A service no longer on your list", "Raked leaves"])
        #expect(job.lines.map(\.serviceID) == [crew.mowing.id.uuidString, salt.id.uuidString, "deleted", "unknown", ""])
        #expect(job.lines.map(\.quantity) == [nil, "3", "a few", nil, nil])
        #expect(job.takenIn?.revision == 1 && job.takenIn?.lines == job.lines && job.takenIn?.notApplied == [])

        let client = try crew.client()
        #expect(client.totalVisits == 1 && client.totalServiceMinutes == 10 && client.lastServiceDate == crew.start + 600)
        // The screens' own context has it, so a Done after this one adds to it.
        #expect(crew.pat.totalVisits == 1)
        // The report is done with; its run may have more to come.
        #expect(crew.reportsHere.isEmpty && crew.sync.heldReports.isEmpty && crew.sync.received.map(\.type) == ["CrewRun"])
        #expect(crew.harness.saved().inbox.count == 1)
    }

    /// Done with nothing recorded, as on the business's own route: billable
    /// once services are added, and listed for that. Not for a comped client.
    @Test(arguments: [false, true])
    func aJobWithNoServicesNeedsThem(_ isComped: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.pat.isComped = isComped
        try crew.harness.context.save()
        await crew.arrive([crew.report { $0.completedServiceIDs = [] }])
        #expect(try crew.job().isBillable == !isComped)
        #expect(WorkBilling.jobsNeedingServices(in: nil, operatorID: "op", in: crew.fresh()).count == (isComped ? 0 : 1))
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: crew.fresh()).isEmpty)
    }

    /// Opening and saving a job's page keeps every line as it was. A price
    /// typed is the line's, still for the same service.
    @Test func savingTheJobsPageLosesNoLine() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.mowing.unitType = "perUnit"
        try crew.harness.context.save()
        await crew.arrive([crew.report {
            $0.quantities = ["a few"]
            $0.customItemNames = ["Raked", "Hauled"]
        }])
        let lines = try crew.job().lines
        let services = ServiceLog.activeServices([crew.mowing], operatorID: "op")
        var page = StopRecording.loading(lines, services: services, zones: [])
        #expect(page.recordLines == lines && page.invoiceLines.isEmpty && page.unreadableFields().isEmpty)
        page.typedPrices[crew.mowing.id.uuidString] = "80"
        page.customItems[0].price = "0"
        let priced = page.recordLines
        #expect(priced.map(\.price) == [80, 0, 0] && priced.map(\.needsPrice) == [nil, nil, true])
        #expect(priced.map(\.name) == ["Mowing (a few)", "Raked", "Hauled"] && priced[0].serviceID == crew.mowing.id.uuidString)
        #expect(page.invoiceLines.isEmpty)   // one has no price yet
        // Opened and saved again, and again: the $0 one is still there.
        var again = priced
        for _ in 1...2 {
            let reopened = StopRecording.loading(again, services: services, zones: [])
            #expect(reopened.invoiceLines.isEmpty && reopened.unreadableFields().isEmpty)
            again = reopened.recordLines
            #expect(again == priced)
        }
        // Billed only once every line has its price.
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        ServiceLog.update(job, lines: priced, notes: "", performedAt: job.performedAt, minutes: 10, isBillable: true, in: context)
        #expect(job.lines == priced && ServiceLog.billingStatus(of: job, in: context) == .needsPrice)
        var full = page
        full.customItems[1].price = "15"
        ServiceLog.update(job, lines: full.recordLines, notes: "", performedAt: job.performedAt, minutes: 10,
                          isBillable: true, in: context)
        #expect(ServiceLog.billingStatus(of: job, in: context) == .notBilled && ServiceLog.total(of: job) == 95)
        // A contract that covers the service covers it here too.
        let contract = Contract(name: "Season", startDate: crew.start, endDate: crew.start, operatorID: "op")
        contract.serviceIDs = [crew.mowing.id.uuidString]
        contract.pricingRaw = "perVisit"
        contract.price = 75
        #expect(full.invoiceLines(under: contract).map(\.lineTotal) == [75, 15] && full.contractCharge(under: contract) == 75)
    }

    /// Arriving again, on a phone that remembers and on one whose crew state
    /// was erased: what the owner corrected stands, and the client's totals
    /// moved once.
    @Test func theSameReportAgainChangesNothing() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report { $0.notes = "Ice" }
        await crew.arrive([report])
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        ServiceLog.update(job, lines: job.lines, notes: "Ice by the door", performedAt: crew.start + 900, minutes: 25,
                          isBillable: false, now: crew.start + 90_000, in: context)
        job.propertyAddress = "Corrected"
        try context.save()

        await crew.arrive([report])
        try crew.harness.files.eraseAll()
        try crew.harness.knowZone()
        await crew.relaunch()
        await crew.arrive([report])

        let after = try crew.job()
        #expect(after.minutes == 25 && after.notes == "Ice by the door" && after.performedAt == crew.start + 900)
        #expect(after.propertyAddress == "Corrected" && after.id == job.id)
        #expect(try crew.client().totalVisits == 1 && crew.client().totalServiceMinutes == 10)
        #expect(crew.reportsHere.isEmpty)
    }

    /// A job that lost whose it is (from an older backup) is found by its run
    /// and stop, and says it again. Nothing else on it moves.
    @Test func aJobIsFoundByItsRunAndStop() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        await crew.arrive([report])
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        (job.crewReportID, job.performedByID, job.performedByName, job.crewReportData, job.minutes) = ("", "", "", Data(), 33)
        try context.save()
        await crew.arrive([report])
        let after = try crew.job()
        #expect(after.crewReportID == report.recordName && after.performedByName == "Mike" && after.takenIn?.revision == 1)
        #expect(after.minutes == 33)

        // One that isn't of a job is never taken for the job it finds.
        let again = crew.fresh()
        try #require(try again.fetch(FetchDescriptor<ServiceRecord>()).first).crewReportData = Data()
        try again.save()
        var pass = report
        pass.outcome = .belowTrigger
        await crew.arrive([pass])
        #expect(crew.holds == [.changed] && crew.reportsHere.count == 1)
        #expect(try crew.client().totalVisits == 1)
    }

    /// The owner is typing in the client's page as the work arrives. Saving
    /// that writes the whole client, so the job waits for it.
    @Test func aJobWaitsForAnOpenForm() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.pat.notes = "Half typed"
        await crew.arrive([crew.report()])
        #expect(try crew.jobs().isEmpty && crew.reportsHere.count == 1)
        #expect(crew.pat.notes == "Half typed" && crew.harness.context.hasChanges)
        try crew.harness.context.save()
        await crew.sync.publishNow()
        crew.pat.address = "Edited after"
        try crew.harness.context.save()
        let client = try crew.client()
        #expect(client.notes == "Half typed" && client.address == "Edited after")
        #expect(client.totalVisits == 1 && client.totalServiceMinutes == 10)
    }

    /// Late work never moves a client's last service back.
    @Test func theLastServiceNeverMovesBack() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.pat.lastServiceDate = crew.start + 86_400
        try crew.harness.context.save()
        await crew.arrive([crew.report()])
        #expect(try crew.client().lastServiceDate == crew.start + 86_400)
    }

    // MARK: The day's visit

    /// As the business's own Done: the visit is completed, its series goes
    /// on, and ticking it off after makes no second job.
    @Test func theDaysVisitIsCompleted() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit()
        due.isRecurring = true
        due.recurrenceType = .weekly
        let rental = try crew.visit(propertyID: "rental")
        await crew.arrive([crew.report()])

        let job = try crew.job()
        #expect(job.sourceKey == ServiceLog.visitKey(due.id) && job.visitID == due.id.uuidString)
        let visits = try crew.visits()
        #expect(visits.count == 3)
        let done = try #require(visits.first { $0.id == due.id })
        #expect(done.status == .completed && done.completedAt == crew.start + 600 && done.serviceLogged)
        #expect(visits.first { $0.id == rental.id }?.status == .scheduled)
        #expect(visits.last?.status == .scheduled && visits.last?.seriesID == due.seriesID)

        let context = crew.fresh()
        let again = try #require(try context.fetch(FetchDescriptor<ScheduledVisit>()).first { $0.id == due.id })
        ServiceLog.complete(again, among: [again], in: context, now: crew.start + 7_200)
        try context.save()
        #expect(try crew.job().id == job.id)
    }

    /// A route that ran past midnight: the visit is the one of the day the run
    /// began.
    @Test func aNightRunsWorkIsItsFirstDays() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let tonight = try crew.visit(at: crew.start - 3_600)
        _ = try crew.visit(at: crew.start + 86_400)
        await crew.arrive([crew.report(after: 24 * 60)])
        #expect(try crew.job().visitID == tonight.id.uuidString)
    }

    /// Invoiced ahead: the job goes on that invoice, and nothing is left to
    /// bill.
    @Test func anInvoicedVisitTakesTheJob() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit()
        let invoice = ServiceLog.newDraftInvoice(for: crew.pat, items: [], operatorID: "op", now: crew.start,
                                                 in: crew.harness.context)
        due.proposalID = invoice.id.uuidString
        try crew.harness.context.save()
        await crew.arrive([crew.report()])
        let job = try crew.job(), context = crew.fresh()
        #expect(job.invoiceID == invoice.id.uuidString && ServiceLog.billingStatus(of: job, in: context) == .invoiced)
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).isEmpty)
        #expect(WorkBilling.jobsNeedingServices(in: nil, operatorID: "op", in: context).isEmpty)
    }

    /// Ticked off already with its usual services: they and their prices
    /// stay. What the helper recorded beside them is kept, and pointed out.
    @Test(arguments: ["same", "other", "amount"])
    func aVisitTickedOffKeepsItsServices(_ what: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit(services: [crew.mowing.id.uuidString])
        let ticked = try #require(ServiceLog.complete(due, among: [due], in: crew.harness.context, now: crew.start + 60))
        ticked.notes = "Side gate"
        try crew.harness.context.save()
        try #require(ticked.lines.map(\.price) == [40])

        await crew.arrive([crew.report {
            $0.notes = "Ice"
            if what == "other" { $0.customItemNames = ["Salting"] }
            if what == "amount" { $0.quantities = ["2"] }
        }])
        let job = try crew.job()
        #expect(job.id == ticked.id && job.lines.map(\.name) == ["Mowing"] && job.lines.map(\.price) == [40])
        #expect(job.isBillable && job.notes == "Side gate\nIce" && job.performedByName == "Mike")
        #expect(job.performedAt == crew.start + 600 && job.startedAt == crew.start)
        #expect(job.crewReviews == (what == "same" ? [] : [.changed]))
        #expect(job.takenIn?.notApplied.map(\.name) == ["same": [], "other": ["Salting"], "amount": ["Mowing (2)"]][what])
        // As the business's own Done after ticking it off.
        #expect(try crew.client().totalVisits == 1)
    }

    // MARK: Waiting, and what is gone

    /// On a new phone the crew's work can come before the clients.
    @Test func aReportWaitsForItsClient() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.harness.ownImportSucceeded = false
        let gone = UUID().uuidString
        await crew.arrive([crew.report { $0.clientID = gone }])
        #expect(try crew.jobs().isEmpty)
        #expect(crew.holds == [.waitingForClient] && crew.reportsHere.count == 1)
        // One whose client is here waits for nothing.
        await crew.arrive([crew.report(after: 5)])
        #expect(try crew.jobs().count == 1)

        crew.harness.ownImportSucceeded = true
        crew.sync.ownImportSucceeded()
        await crew.sync.publishNow()
        let job = try #require(try crew.jobs().first { $0.clientID == gone })
        #expect(job.clientName == "Pat's old name" && job.propertyAddress == "9 Side Street" && job.propertyID == gone)
        #expect(crew.reportsHere.isEmpty)
        // Nobody to bill it to: only the other job is offered.
        let work = WorkBilling.unbilledWork(in: nil, operatorID: "op", in: crew.fresh())
        #expect(work.flatMap(\.records).map(\.clientID) == [crew.pat.id.uuidString])
        #expect(WorkBilling.jobsNeedingServices(in: nil, operatorID: "op", in: crew.fresh()).isEmpty)
    }

    @Test func theAppsOwnImportIsHeard() {
        let watch = CloudImportWatch(health: SyncHealth(defaults: UserDefaults(suiteName: "crew-\(UUID())") ?? .standard))
        var heard = 0
        watch.onImportSucceeded = { heard += 1 }
        watch.record(SyncEvent(kind: .importing, started: Date(), ended: Date(), succeeded: false))
        #expect(heard == 0)
        watch.record(SyncEvent(kind: .importing, started: Date(), ended: Date(), succeeded: true))
        #expect(heard == 1)
    }

    @Test(arguments: [true, false])
    func aDeletedRouteOrStopStopsNothing(_ hasRun: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        crew.harness.context.delete(try #require(crew.route))
        try crew.harness.context.save()
        await crew.arrive([report], run: hasRun)
        let job = try crew.job()
        #expect(job.routeName == (hasRun ? "Monday early" : "") && job.routeID == report.routeID)
        #expect(job.runDay == (hasRun ? crew.start - 3_600 : nil) && job.lines.count == 1)
    }

    /// The run tells the day and the route. Reports of a fetch still going on
    /// aren't looked at, nor one from the last launch before a fetch is over.
    @Test func aReportWaitsForItsRun() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        crew.sync.handle(.willFetch)
        crew.sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: report.record, zoneID: CrewCloudRecordTests.zone)], deletions: []))
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        #expect(crew.holds.isEmpty && crew.reportsHere.count == 1)

        await crew.relaunch()
        #expect(crew.holds == [.waitingForRun])
        #expect(try crew.jobs().isEmpty)
        // It never comes: the route is still the business's own.
        await crew.arrive([], run: false)
        #expect(try crew.job().routeName == "Monday")
        #expect(try crew.job().runDay == nil)
    }

    /// A fetch that failed may have left the run behind, whether or not one
    /// before it ended well: the report waits for the next.
    @Test(arguments: [false, true])
    func aFailedFetchIsNotTheEndOfTheWait(_ oneEndedWell: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        if oneEndedWell { await crew.arrive([], run: false) }
        await crew.arrive([crew.report()], run: false, failed: true)
        #expect(crew.holds == [.waitingForRun] && crew.reportsHere.count == 1)
        #expect(try crew.jobs().isEmpty)
        // Another zone's fetch says nothing of this one's.
        crew.sync.handle(.zoneFetchEnded(zoneName: "Other", failed: false))
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        #expect(crew.holds == [.waitingForRun])
        // Nor does a fetch that ends without reaching it.
        crew.sync.handle(.willFetch)
        crew.sync.handle(.didFetch)
        await crew.sync.publishNow()
        #expect(crew.holds == [.waitingForRun])

        await crew.arrive([])
        #expect(try crew.job().routeName == "Monday early" && crew.reportsHere.isEmpty)
        #expect(try crew.job().runDay == crew.start - 3_600)
    }

    /// After a launch, a fetch with nothing new in the zone may end without a
    /// word of the zone: the wait is over all the same.
    @Test func aFetchWithNothingNewEndsTheWait() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()], run: false, failed: true)
        await crew.relaunch()
        #expect(crew.holds == [.waitingForRun] && crew.reportsHere.count == 1)
        #expect(try crew.jobs().isEmpty)

        crew.sync.handle(.willFetch)
        crew.sync.handle(.didFetch)
        await crew.sync.publishNow()
        #expect(crew.holds.isEmpty && crew.reportsHere.isEmpty)
        #expect(try crew.job().routeName == "Monday")
        #expect(try crew.job().runDay == nil)
    }

    /// A failed fetch is forgotten with the zone it was of: after another
    /// business, another account, or a zone made anew, a fetch that ends
    /// without a word of the zone ends the wait.
    @Test(arguments: ["other business", "signed out", "zone deleted", "erased"])
    func aFailedFetchIsForgottenWithItsZone(_ what: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([], run: false, failed: true)
        switch what {
        case "other business":
            crew.sync.operatorID = "someone else"
            crew.sync.operatorID = "op"
            await crew.sync.publishNow()
        case "signed out":
            crew.sync.handle(.signedOut)
            await crew.sync.publishNow()
        case "zone deleted":
            crew.sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
            await crew.sync.startSharing()
        default:
            try crew.sync.eraseLocalState()
            await crew.sync.startSharing()
        }
        crew.sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        try #require(crew.sync.knowsZone)
        crew.sync.handle(.willFetch)
        crew.sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: crew.report().record, zoneID: CrewCloudRecordTests.zone)],
                                  deletions: []))
        crew.sync.handle(.didFetch)
        await crew.sync.publishNow()
        #expect(crew.holds.isEmpty && crew.reportsHere.isEmpty)
        #expect(try crew.job().routeName == "Monday" && crew.job().runDay == nil)
    }

    /// A report an older PlowR couldn't read, fetched again by name after an
    /// update: a job at once, with nothing else happening.
    @Test func aReportReadAfterAnUpdateBecomesAJob() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report()
        var newer = report.record
        newer.fields[CrewFormat.field] = .whole(CrewFormat.current + 1)
        crew.sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: newer, zoneID: CrewCloudRecordTests.zone),
                                            CrewCloudRecord.ckRecord(from: crew.theRun.record, zoneID: CrewCloudRecordTests.zone)],
                                  deletions: []))
        try #require(crew.sync.unread.map(\.name) == [report.recordName])

        crew.harness.build = "2.3.0 2"
        crew.harness.wait = {}
        await crew.relaunch()
        await crew.sync.readingAgain?.value
        crew.harness.engine?.answer = CrewRecordsAgain(records: [
            CrewCloudRecordTests.Saved.make(report.record, by: "_mike", changedBy: "_mike", at: crew.start + 700)
        ])
        crew.sync.appBecameActive()
        await crew.sync.scheduledPass?.value
        #expect(try crew.jobs().isEmpty)
        await crew.sync.readingAgain?.value
        #expect(crew.sync.unread.isEmpty)
        await crew.sync.scheduledPass?.value
        #expect(try crew.job().routeName == "Monday early" && crew.reportsHere.isEmpty)
    }

    /// Work already done comes in whatever the owner pays.
    @Test func aReadOnlyOwnersReportsComeIn() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        for index in 0..<12 { crew.harness.context.insert(Client(name: "C\(index)", phone: "", address: "", operatorID: "op")) }
        try crew.harness.context.save()
        crew.harness.plan = .lapsed
        await crew.arrive([crew.report()])
        #expect(try crew.jobs().count == 1)
    }

    // MARK: What can't be saved

    /// Nothing half made: no job, no visit done, no total moved. The report
    /// is still here after a relaunch, and goes in once there is room.
    @Test func aFailedSaveLeavesTheReport() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        _ = try crew.visit()
        crew.harness.saveJob = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        await crew.arrive([crew.report()])
        for _ in 0..<2 {
            crew.sync.appBecameActive()
            await crew.sync.publishNow()
        }
        #expect(crew.sync.heldReports.map(\.hold) == [.notSaved] && crew.sync.heldReports.map(\.failures) == [3])
        #expect(try crew.jobs().isEmpty && crew.visits().map(\.status) == [.scheduled])
        #expect(try crew.client().totalVisits == 0 && crew.client().lastServiceDate == nil)
        #expect(!crew.harness.context.hasChanges)

        await crew.relaunch()
        #expect(crew.sync.heldReports.map(\.failures) == [4])
        crew.harness.saveJob = { try $0.save() }
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        #expect(try crew.job().visitID.isEmpty == false && crew.client().totalVisits == 1)
        #expect(crew.sync.heldReports.isEmpty && crew.harness.saved().importFailures.isEmpty)
    }

    /// One that can't be a job without guessing is kept and listed.
    @Test(arguments: ["run", "stop", "start", "finish"])
    func aReportThatCantBeAJobIsListed(_ missing: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let report = crew.report {
            switch missing {
            case "run": $0.runID = "r"
            case "stop": $0.stopID = "s"
            case "start": $0.startedAt = nil
            default: $0.finishedAt = nil
            }
        }
        await crew.arrive([report])
        await crew.relaunch()
        #expect(crew.sync.heldReports == [CrewHeldReport(name: report.recordName, hold: .unusable)])
        #expect(try crew.jobs().isEmpty)
        #expect(crew.reportsHere == [report.recordName])
    }

    /// A stop with no client: a job when something was entered there, with
    /// nobody to bill. A fuel stop isn't one, and is listed.
    @Test func aStopWithNoClientIsAJobWhenSomethingWasEntered() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let fuel = crew.report { $0.clientID = ""; $0.completedServiceIDs = []; $0.clientName = "Fuel" }
        let dump = crew.report(after: 5) { $0.clientID = ""; $0.completedServiceIDs = []; $0.clientName = "Dump"; $0.notes = "Two loads" }
        crew.harness.ownImportSucceeded = false   // there is no client to wait for
        await crew.arrive([fuel, dump])
        let job = try crew.job()
        #expect(job.clientName == "Dump" && job.clientID.isEmpty && job.notes == "Two loads")
        #expect(crew.sync.heldReports == [CrewHeldReport(name: fuel.recordName, hold: .nothingEntered)])
        #expect(WorkBilling.jobsNeedingServices(in: nil, operatorID: "op", in: crew.fresh()).isEmpty)
    }

    /// Passes, and a later version of a job that is in: kept for later, and
    /// the job isn't touched.
    @Test func whatIsNotANewJobIsKept() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let first = crew.report()
        await crew.arrive([first])
        var later = first
        (later.revision, later.minutes) = (2, 55)
        let pass = crew.report(after: 5) { $0.outcome = .belowTrigger }
        await crew.arrive([later, pass])
        #expect(try crew.job().minutes == 10 && crew.job().takenIn?.revision == 1)
        #expect(Set(crew.holds) == [.changed, .passed] && crew.reportsHere.count == 2)
    }

    /// Taken out of iCloud before it was in the log: this is the only copy.
    @Test func aReportDeletedInICloudStillComesIn() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.harness.ownImportSucceeded = false
        let report = crew.report { $0.clientID = UUID().uuidString }
        await crew.arrive([report])
        crew.sync.handle(.fetched(records: [], deletions: [CrewDeletedRecord(zoneName: CrewSync.zoneName, name: report.recordName,
                                                                             type: "CrewStopReport")]))
        crew.harness.ownImportSucceeded = true
        crew.sync.ownImportSucceeded()
        await crew.sync.publishNow()
        #expect(try crew.jobs().count == 1)
    }

    // MARK: Whether it may

    @Test(arguments: ["switch off", "sync off", "erased", "other business", "no iCloud"])
    func nothingComesInWhenItMayNot(_ why: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.harness.ownImportSucceeded = false
        await crew.arrive([crew.report { $0.clientID = UUID().uuidString }])
        try #require(crew.holds == [.waitingForClient])
        crew.harness.ownImportSucceeded = true
        switch why {
        case "switch off": crew.harness.defaults.set(false, forKey: CrewSync.switchKey)
        case "sync off": crew.harness.syncOff = true
        case "erased": try? await crew.sync.deleteZone()
        case "other business":
            let other = CrewBusiness(businessID: CrewBusiness.id(for: "someone"), companyName: "Other", phone: "",
                                     crewActive: true, minimumAppVersion: "2.2.0")
            crew.sync.handle(.fetched(records: [CrewCloudRecord.ckRecord(from: other.record, zoneID: CrewCloudRecordTests.zone)], deletions: []))
        default: crew.harness.skips = true
        }
        crew.sync.appBecameActive()
        await crew.sync.publishNow()
        #expect(try crew.jobs().isEmpty)
        #expect(crew.harness.saved().inbox.count == 2)
    }

    /// Sharing was stopped on another device: what had come here still goes in.
    @Test func whatCameBeforeTheZoneWentGoesIn() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.harness.ownImportSucceeded = false
        // One of them without its run, which can't come any more.
        await crew.arrive([crew.report { $0.clientID = UUID().uuidString },
                           crew.report(after: 5) { $0.clientID = UUID().uuidString; $0.runID = UUID().uuidString }])
        crew.sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        crew.harness.ownImportSucceeded = true
        await crew.relaunch()
        #expect(crew.sync.status == .problem(.zoneDeleted))
        #expect(try crew.jobs().count == 2)
    }

    // MARK: Who did it

    @Test func theNameGoesByICloudsID() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let store = FakeCrewShareStore()
        store.participants = [
            CrewParticipant(id: "owner", isOwner: true, acceptance: .accepted, name: "Owner", userRecordID: "_owner"),
            CrewParticipant(id: "h1", acceptance: .accepted, name: " Mike Reed ", userRecordID: "_mike"),
            CrewParticipant(id: "h2", acceptance: .accepted, name: "Dana", userRecordID: "whatever-the-phone-says"),
            CrewParticipant(id: "h3", acceptance: .pending, phone: "603-555-0101")
        ]
        let model = CrewModel(sync: crew.sync, makeStore: { store })
        await model.refreshMembers()
        #expect(crew.harness.saved().names == ["_mike": "Mike Reed", "whatever-the-phone-says": "Dana"])
        // Taken off the crew since: the name last seen stays.
        store.participants = [CrewParticipant(id: "h2", acceptance: .accepted, name: "Dana", userRecordID: "whatever-the-phone-says")]
        await model.refreshMembers()

        await crew.arrive([crew.report()])
        let job = try crew.job()
        #expect(job.performedByID == "_mike" && job.performedByName == "Mike Reed")
    }

    @Test func whoDidItWithNoNameFromTheShare() {
        func performer(_ maker: String?, _ said: String) -> [String] {
            var report = CrewRecordTests.report
            report.memberName = said
            let who = CrewImportRules.performer(of: report, origin: CrewRecordOrigin(createdBy: maker), names: ["m": "Wrong"])
            return [who.id, who.name]
        }
        #expect(performer("_mike", "Mike") == ["_mike", "Mike"])
        #expect(performer("_mike", " ") == ["_mike", "A helper"])
        // iCloud didn't say who: a helper all the same, never the owner.
        #expect(performer(nil, "Mike") == ["", "Mike"])
        #expect(performer(nil, "") == ["", "A helper"])
        // Made with the business's own account.
        #expect(performer(CKCurrentUserDefaultName, "Mike") == ["", ""])
    }

    /// Someone else changed it: in the log, and held.
    @Test func aReportChangedByAnotherIsHeld() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report { $0.completedServiceIDs = [] }], changedBy: "_dana")
        let job = try crew.job()
        #expect(job.crewReviews == [.otherHand] && !job.isBillable && job.performedByID == "_mike")
        #expect(!CrewImportRules.isByAnotherHand(CrewRecordOrigin(createdBy: "_mike")))
    }

    // MARK: Two records, one key

    private func crewJob(_ report: String, revision: Int = 1, run: String, at created: Date) -> ServiceRecord {
        let job = ServiceRecord(operatorID: "op", sourceKey: "visit:v", source: .route)
        (job.crewReportID, job.runID, job.createdAt, job.startedAt) = (report, run, created, created)
        job.takenIn = CrewTakenIn(revision: revision)
        job.performedByName = report
        return job
    }

    /// Two devices can each give the day's visit to another person's work.
    @Test func twoPeoplesJobsAreNeverMerged() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context
        let own = ServiceRecord(operatorID: "op", sourceKey: "visit:v", source: .route)
        (own.runID, own.createdAt) = ("own", crew.start + 2)
        let all = [crewJob("mike", run: "a", at: crew.start), crewJob("pat", run: "b", at: crew.start + 1), own,
                   crewJob("mike2", run: "a", at: crew.start + 2),   // another stop of Mike's run
                   crewJob("pat", run: "b", at: crew.start + 3)]
        all.forEach { context.insert($0) }
        try context.save()
        // Only the second copy of Pat's goes.
        #expect(ServiceLog.mergeDuplicates(in: context, now: crew.start + 200_000) == 1)
        #expect(try crew.jobs().map(\.crewReportID).sorted() == ["", "mike", "mike2", "pat"])
    }

    /// One device ticked the visit off, the other took in the report.
    @Test func copiesOfOneJobKeepWhatTheReportSaid() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context
        let ticked = ServiceRecord(operatorID: "op", sourceKey: "visit:v", source: .visit)
        ticked.createdAt = crew.start
        ticked.lines = [ServiceRecord.Line(serviceID: "a", name: "Mowing", unitType: "flat", price: 40)]
        let older = crewJob("mike", revision: 1, run: "a", at: crew.start + 1)
        older.lines = [ServiceRecord.Line(serviceID: "a", name: "Mowing", unitType: "flat", price: 0, needsPrice: true),
                       ServiceRecord.Line(serviceID: "", name: "Raked", unitType: "flat", price: 0, needsPrice: true)]
        let newer = crewJob("mike", revision: 2, run: "a", at: crew.start + 2)
        newer.crewReviewRaw = "changed,fromLater"
        [ticked, older, newer].forEach { context.insert($0) }
        try context.save()
        #expect(ServiceLog.mergeDuplicates(in: context, now: crew.start + 200_000) == 2)
        let job = try crew.job()
        #expect(job.id == ticked.id && job.crewReportID == "mike" && job.performedByName == "mike" && job.takenIn?.revision == 2)
        #expect(job.crewReviewRaw == "changed,fromLater")
        // The helper's services are what was done, one at the price it was
        // ticked off at. The other is never billed at $0.
        #expect(job.lines.map(\.price) == [40, 0] && job.lines.map(\.needsPrice) == [nil, true])
        #expect(ServiceLog.billingStatus(of: job, in: context) == .needsPrice)
    }
}
