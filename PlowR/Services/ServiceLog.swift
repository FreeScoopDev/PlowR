import Foundation
import SwiftData

/// Writes the Service Log (ServiceRecord): one record each time work is done
/// at a property, when a route stop is completed or a scheduled visit is
/// marked complete.
///
/// Each record has a source key, so writing the same work again (the stop
/// completed after its services were recorded, say) updates that record
/// instead of adding a second one.
///
/// A route stop and a scheduled visit can be the same work: routes are built
/// from the day's visits, and running one used to leave the visit "due", to
/// be ticked off again later. Completing a stop now completes the client's
/// visit for that day when there's exactly one (Joe's call), and both write
/// the one record, under the visit's key.
enum ServiceLog {
    static func stopKey(run: UUID, stop: UUID) -> String { "stop:\(run.uuidString):\(stop.uuidString)" }
    static func visitKey(_ visitID: UUID) -> String { "visit:\(visitID.uuidString)" }

    /// The record with this source key, if there is one. The oldest, if two
    /// devices each made one: every device then updates the same one.
    static func record(forKey key: String, in context: ModelContext) -> ServiceRecord? {
        let descriptor = FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.sourceKey == key })
        return oldest((try? context.fetch(descriptor)) ?? [])
    }

    /// The oldest of `records` by creation, then by ID: every device picks
    /// the same one, even from two made in the same instant.
    static func oldest(_ records: [ServiceRecord]) -> ServiceRecord? {
        records.min { isOlder($0, than: $1) }
    }

    private static func isOlder(_ a: ServiceRecord, than b: ServiceRecord) -> Bool {
        a.createdAt != b.createdAt ? a.createdAt < b.createdAt : a.id.uuidString < b.id.uuidString
    }

    /// `items` by the age of the oldest of each one's records, as `oldest`
    /// tells age.
    static func byAge<Item>(_ items: [Item], _ records: (Item) -> [ServiceRecord]) -> [Item] {
        items.compactMap { item in oldest(records(item)).map { (item, $0) } }
            .sorted { isOlder($0.1, than: $1.1) }
            .map(\.0)
    }

    /// A client's records, newest first.
    static func records(ofClient clientID: String, in context: ModelContext) -> [ServiceRecord] {
        let descriptor = FetchDescriptor<ServiceRecord>(
            predicate: #Predicate { $0.clientID == clientID },
            sortBy: [SortDescriptor(\.performedAt, order: .reverse)])
        return (try? context.fetch(descriptor)) ?? []
    }

    /// The record for `key`, made (for `client`) if there isn't one yet, and
    /// whether it was just made. A new record is billable unless the client
    /// is comped: that is decided when the work is done, not changed later.
    private static func record(forKey key: String, source: ServiceRecordSource, operatorID: String,
                               client: Client, in context: ModelContext) -> (record: ServiceRecord, isNew: Bool) {
        if let existing = record(forKey: key, in: context) { return (existing, false) }
        return (newRecord(forKey: key, source: source, operatorID: operatorID, client: client, in: context), true)
    }

    /// A new record for `client`'s work, inserted. Billable unless the client
    /// is comped: that is decided when the work is done, not changed later.
    private static func newRecord(forKey key: String, source: ServiceRecordSource, operatorID: String,
                                  client: Client, in context: ModelContext) -> ServiceRecord {
        newRecord(forKey: key, source: source, operatorID: operatorID, clientID: client.id.uuidString,
                  isBillable: !client.isComped, in: context)
    }

    private static func newRecord(forKey key: String, source: ServiceRecordSource, operatorID: String,
                                  clientID: String, isBillable: Bool, in context: ModelContext) -> ServiceRecord {
        let record = ServiceRecord(operatorID: operatorID, sourceKey: key, source: source)
        record.clientID = clientID
        // A client's main property will have the client's ID (Properties).
        record.propertyID = clientID
        record.isBillable = isBillable
        context.insert(record)
        return record
    }

    // MARK: - A route stop

    /// Records the work at `stop` on route run `run`: its times, and the
    /// services recorded on it so far. Called when the stop is completed.
    /// If the client has exactly one visit on the run's day (`runDay`,
    /// ActiveRouteStore.runDay; the stop's own start when that isn't known), it's
    /// completed too and shares the record (`visitForStop`).
    @discardableResult
    static func recordStop(_ stop: RouteStop, of client: Client, run: UUID, operatorID: String,
                           startedAt: Date, runDay: Date? = nil, finishedAt: Date, minutes: Double,
                           in context: ModelContext, calendar: Calendar = .current) -> ServiceRecord {
        let work = StopWork(stop, of: client, run: run, startedAt: startedAt, runDay: runDay,
                            finishedAt: finishedAt, minutes: minutes)
        let record = recordStop(work, operatorID: operatorID, in: context, calendar: calendar)
        fillLines(of: record, from: stop, client: client, in: context)
        if record.notes.isEmpty, !stop.completedNotes.isEmpty { record.notes = stop.completedNotes }
        return record
    }

    /// Records that `work` was done: its record, found or made
    /// (`recordForStop`), with its times, and the day's visit it shares
    /// completed. The one path for every finished stop. The services and
    /// notes are the caller's to add.
    ///
    /// **Called again for the same work, it writes the times, minutes, name,
    /// and place again**, over anything the owner corrected on the job's page.
    /// That is right for a stop completed again on its own route. A helper's
    /// report arrives any number of times, so `CrewImporter` first looks for a
    /// job from that report, then for one from its run and stop, and calls
    /// this only when there is neither. `targetForStop` says, before, whether
    /// a record is there already.
    @discardableResult
    static func recordStop(_ work: StopWork, operatorID: String, in context: ModelContext,
                           calendar: Calendar = .current) -> ServiceRecord {
        let record = recordForStop(work, operatorID: operatorID, isFinished: true, in: context, calendar: calendar).record
        record.startedAt = work.startedAt
        record.performedAt = work.finishedAt
        record.minutes = max(0, work.minutes)
        return record
    }

    /// The stop's services (`completedServiceIDs`) put on `record` at the
    /// catalog's prices for the stop's place (`lines(for:)`), only when the
    /// record has no lines: Record Services' own lines (typed prices, custom
    /// items) stand. Writes the lines and nothing else. Completing a stop
    /// and the recap's Record Expected Services (RecapServiceRecorder) both
    /// write through here, so the two price a stop the same way.
    static func fillLines(of record: ServiceRecord, from stop: RouteStop, client: Client, in context: ModelContext) {
        guard record.lines.isEmpty, !stop.completedServiceIDs.isEmpty else { return }
        record.lines = lines(for: stop.completedServiceIDs, client: client, propertyID: stop.propertyID, in: context)
    }

    /// The record for the work at `stop` on run `run`, made if there's none
    /// yet, with who, where and which route filled in, and the day's visit it
    /// shares, if any (not completed here). Record Services writes to it
    /// before the stop is completed and completing adds the times, so both
    /// must find the same one: first by run and stop, which doesn't change
    /// at midnight; failing that by the day the run belongs to (`runDay`),
    /// so a stop reached after midnight on a night route is still that
    /// night's work. Only an old checkpoint with no run start falls back to
    /// the day the stop was started (`startedAt`), never the time of saving.
    /// The record keeps `runDay`, so the same day is known later (`routeJob(for:)`).
    static func recordForStop(_ stop: RouteStop, of client: Client, run: UUID, operatorID: String,
                              startedAt: Date, runDay: Date? = nil, in context: ModelContext,
                              calendar: Calendar = .current) -> (record: ServiceRecord, visit: ScheduledVisit?) {
        recordForStop(StopWork(stop, of: client, run: run, startedAt: startedAt, runDay: runDay),
                      operatorID: operatorID, in: context, calendar: calendar)
    }

    /// The same for `work`, however it was come by. `isFinished` completes the
    /// visit too.
    static func recordForStop(_ work: StopWork, operatorID: String, isFinished: Bool = false, in context: ModelContext,
                              calendar: Calendar = .current) -> (record: ServiceRecord, visit: ScheduledVisit?) {
        let (key, visit) = lookup(work, in: context, calendar: calendar)
        let existing = Self.record(forKey: key, in: context)
        let record = existing ?? newRecord(forKey: key, source: .route, operatorID: operatorID,
                                           clientID: work.clientID, isBillable: work.isBillable, in: context)
        // A record completed from the Schedule keeps its date until the
        // stop's times arrive.
        if existing == nil { record.performedAt = work.startedAt }
        if let visit { take(visit, for: [record], of: work, isFinished: isFinished, in: context) }
        record.clientName = work.clientName
        record.propertyID = work.propertyID
        record.propertyAddress = work.address
        record.routeID = work.routeID
        record.routeName = work.routeName
        // With the run: another run's day must not stay on a record this one takes over.
        if work.runDay != nil || record.runID != work.run.uuidString { record.runDay = work.runDay }
        record.runID = work.run.uuidString
        record.stopID = work.stop.uuidString
        return (record, visit)
    }

    /// `visit` is the one whose work `records`, copies of one job, are: billed
    /// on the invoice already made for it, and, once the work `isFinished`,
    /// completed, with its series continued. Their key is the caller's to give.
    private static func take(_ visit: ScheduledVisit, for records: [ServiceRecord], of work: StopWork, isFinished: Bool,
                             in context: ModelContext) {
        for record in records {
            record.visitID = visit.id.uuidString
            record.source = .route
            billFromVisit(record, visit, in: context)
        }
        visit.serviceLogged = true
        guard isFinished, visit.status == .scheduled else { return }
        if client(work.clientID, in: context) != nil {
            markCompleted(visit, at: work.finishedAt, in: context)
        } else {
            // Kept when its client was deleted: it was done, and nothing
            // more is booked for a client who is gone.
            visit.status = .completed
            visit.completedAt = work.finishedAt
        }
    }

    /// A finished job whose client has only now been said takes the day's
    /// visit, as it would have when it was recorded. `records`: every copy of
    /// it, with its client and place. A visit with a job of its own keeps
    /// that one, and the two are two jobs at one place (`CrewTwoPeople`). A
    /// stop the helper has since passed leaves the visit due, and its job
    /// keeps which one it was (`takeVisitAfterPass`).
    static func takeVisit(for records: [ServiceRecord], in context: ModelContext, calendar: Calendar = .current) {
        // Of a client chosen before, if any.
        for record in records { record.setVisitLeftDue(nil) }
        guard let work = oldest(records).flatMap({ StopWork(finished: $0) }),
              let visit = visitForStop(work, in: context, calendar: calendar),
              record(forKey: visitKey(visit.id), in: context) == nil else { return }
        guard !records.contains(where: \.isPassedAndNotBilled) else {
            if visit.status == .scheduled { records.forEach { $0.setVisitLeftDue(visit.id.uuidString) } }
            return
        }
        for record in records { record.sourceKey = visitKey(visit.id) }
        take(visit, for: records, of: work, isFinished: true, in: context)
    }

    /// A job whose stop was passed counts as done after all, by the owner's
    /// answer or the helper's: it takes the visit it was kept from when its
    /// client was chosen (`CrewTakenIn.visitLeftDue`), or that work could be
    /// billed twice. Only that one, still due there that day: any other is
    /// work still to be done. `records`: every copy of the job. `answered`: the
    /// one whose page the owner has just said it on, if the others still wait
    /// for that answer.
    static func takeVisitAfterPass(for records: [ServiceRecord], answered: ServiceRecord? = nil, in context: ModelContext,
                                   calendar: Calendar = .current) {
        // One that isn't here may be on its way from iCloud, and is waited for.
        guard let id = records.lazy.compactMap(\.visitLeftDue).first,
              !(answered.map { [$0] } ?? records).contains(where: \.isPassedAndNotBilled),
              records.allSatisfy({ $0.visitID.isEmpty && $0.invoiceID.isEmpty }),
              let work = oldest(records).flatMap({ StopWork(finished: $0) }),
              let visit = scheduledVisit(id, in: context) else { return }
        for record in records { record.setVisitLeftDue(nil) }
        guard visit.status == .scheduled, visit.clientID == work.clientID,
              Place.id(clientID: visit.clientID, propertyID: visit.propertyID) == work.propertyID,
              calendar.isDate(visit.scheduledDate, inSameDayAs: work.matchDay),
              record(forKey: visitKey(visit.id), in: context) == nil else { return }
        for record in records { record.sourceKey = visitKey(visit.id) }
        take(visit, for: records, of: work, isFinished: true, in: context)
    }

    /// The record `recordForStop` would use, if it exists yet; nothing is made.
    static func existingRecordForStop(_ stop: RouteStop, of client: Client, run: UUID, startedAt: Date,
                                      runDay: Date? = nil,
                                      in context: ModelContext, calendar: Calendar = .current) -> ServiceRecord? {
        let found = lookup(StopWork(stop, of: client, run: run, startedAt: startedAt, runDay: runDay),
                           in: context, calendar: calendar)
        return record(forKey: found.key, in: context)
    }

    /// Whether nothing is recorded for `stop` on run `run` yet, so the route
    /// screen's "Done:" button may record its expected services
    /// (OneTapServices): no services on the stop, none on its record, and
    /// its work isn't on an invoice (one made for the day's visit before the
    /// work counts), so a bill is never changed. The button's label and the
    /// store's completion both ask this, so they can't disagree.
    static func hasNothingRecorded(for stop: RouteStop, of client: Client, run: UUID, startedAt: Date,
                                   runDay: Date? = nil,
                                   in context: ModelContext, calendar: Calendar = .current) -> Bool {
        guard stop.completedServiceIDs.isEmpty else { return false }
        // One lookup for both checks: the route screen asks this as it draws.
        let found = lookup(StopWork(stop, of: client, run: run, startedAt: startedAt, runDay: runDay),
                           in: context, calendar: calendar)
        if let record = record(forKey: found.key, in: context),
           !record.lines.isEmpty || invoice(of: record, in: context) != nil { return false }
        // As invoiceForStop: an invoice made for the day's visit before the work.
        return found.visit.flatMap { invoice(ofVisit: $0, in: context) } == nil
    }

    /// What completing `stop` would write to, as it is now: the record it
    /// would fill (nil: it would make one) and the day's visit it would
    /// share. Nothing is made or changed. Undo after Complete Stop reads it
    /// first, to know what to put back.
    static func targetForStop(_ stop: RouteStop, of client: Client, run: UUID, startedAt: Date,
                              runDay: Date? = nil, in context: ModelContext,
                              calendar: Calendar = .current) -> (record: ServiceRecord?, visit: ScheduledVisit?) {
        targetForStop(StopWork(stop, of: client, run: run, startedAt: startedAt, runDay: runDay),
                      in: context, calendar: calendar)
    }

    /// The same for `work`, however it was come by: no record here means
    /// `recordStop` would make one.
    static func targetForStop(_ work: StopWork, in context: ModelContext,
                              calendar: Calendar = .current) -> (record: ServiceRecord?, visit: ScheduledVisit?) {
        let found = lookup(work, in: context, calendar: calendar)
        return (record(forKey: found.key, in: context), found.visit)
    }

    /// The invoice the work at `stop` is already on: its record's, or, before
    /// there's a record, the one made for the day's visit it will share.
    static func invoiceForStop(_ stop: RouteStop, of client: Client, run: UUID, startedAt: Date,
                               runDay: Date? = nil,
                               in context: ModelContext, calendar: Calendar = .current) -> Proposal? {
        let found = lookup(StopWork(stop, of: client, run: run, startedAt: startedAt, runDay: runDay),
                           in: context, calendar: calendar)
        if let record = record(forKey: found.key, in: context), let invoice = invoice(of: record, in: context) {
            return invoice
        }
        return found.visit.flatMap { invoice(ofVisit: $0, in: context) }
    }

    /// The day a stop's work is matched to a visit by: the day its run
    /// belongs to (the day it started, or the date the driver set), so a
    /// night route that runs past midnight completes that
    /// night's visits, never the next day's. A checkpoint from before the run
    /// start was kept has none: then the day the stop was started, as before.
    /// Only the matching: the record's own times stay the real clock times.
    static func matchDay(_ startedAt: Date, _ runDay: Date?) -> Date {
        runDay ?? startedAt
    }

    /// The one rule for which record a stop's work is: the one this run
    /// already has for the stop, or else the visit on its `matchDay`, or the
    /// stop's own.
    private static func lookup(_ work: StopWork, in context: ModelContext,
                               calendar: Calendar) -> (key: String, visit: ScheduledVisit?) {
        if let existing = runRecord(run: work.run, stop: work.stop, in: context) {
            return (existing.sourceKey, scheduledVisit(existing.visitID, in: context))
        }
        let visit = visitForStop(work, in: context, calendar: calendar)
        return (visit.map { visitKey($0.id) } ?? stopKey(run: work.run, stop: work.stop), visit)
    }

    /// The record run `run` has for the stop with ID `stop`, whatever its key
    /// (a stop that shared the day's visit is under the visit's); the oldest,
    /// as `record(forKey:)`. Found by IDs, so the stop itself can be gone.
    static func runRecord(run: UUID, stop: UUID, in context: ModelContext) -> ServiceRecord? {
        let runID = run.uuidString
        let stopID = stop.uuidString
        let descriptor = FetchDescriptor<ServiceRecord>(
            predicate: #Predicate { $0.runID == runID && $0.stopID == stopID })
        return oldest((try? context.fetch(descriptor)) ?? [])
    }

    private static func scheduledVisit(_ id: String, in context: ModelContext) -> ScheduledVisit? {
        guard !id.isEmpty else { return nil }
        // Matched by string: a #Predicate on `id` clashes with SwiftData's own id.
        return try? context.fetch(FetchDescriptor<ScheduledVisit>()).first { $0.id.uuidString == id }
    }

    /// The client's visit that `work` is: their only visit at that place on
    /// its `matchDay` that's scheduled or done. None when there
    /// are two or more (which one was it?), or when that visit's work is
    /// already another stop's: done by another run (a second pass is its own
    /// work), or another stop for the client on this run. A visit another
    /// run recorded but never completed is taken over by this one, so the
    /// visit gets completed. But one person's work is never taken over by
    /// another's: not a helper's job, nor by one. Work of a stop with no
    /// client is no one's visit.
    static func visitForStop(_ work: StopWork, in context: ModelContext,
                             calendar: Calendar = .current) -> ScheduledVisit? {
        guard !work.clientID.isEmpty else { return nil }
        let sameDay = visits(ofClient: work.clientID, at: work.propertyID, on: work.matchDay,
                             in: context, calendar: calendar)
        guard sameDay.count == 1, let visit = sameDay.first else { return nil }
        guard let claimed = record(forKey: visitKey(visit.id), in: context) else { return visit }
        // Done from the Schedule (no run yet).
        if claimed.runID.isEmpty { return visit }
        if claimed.runID == work.run.uuidString { return claimed.stopID == work.stop.uuidString ? visit : nil }
        return visit.status == .scheduled && !work.isHelpers && claimed.crewReportID.isEmpty ? visit : nil
    }

    /// The client's visits on `day` (midnight to midnight) at `place`
    /// (`Place.id`) that are scheduled or done: what a stop's work can be
    /// matched to, both ways (`visitForStop`, `routeJob(for:)`).
    private static func visits(ofClient clientID: String, at place: String, on day: Date, in context: ModelContext,
                               calendar: Calendar) -> [ScheduledVisit] {
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        let descriptor = FetchDescriptor<ScheduledVisit>(predicate: #Predicate {
            $0.clientID == clientID && $0.scheduledDate >= start && $0.scheduledDate < end
        })
        // At the same place: the rental's visit isn't the main house's stop.
        // Compared by ID, found or not: a removed property's visit is never the main house's.
        return ((try? context.fetch(descriptor)) ?? [])
            .filter { $0.status == .scheduled || $0.status == .completed }
            .filter { Place.id(clientID: clientID, propertyID: $0.propertyID) == place }
    }

    /// The route job already on file for `visit`'s work: `visitForStop` the
    /// other way round, for a visit a route ran but didn't take (the client
    /// had two visits that day, or the visit reached this device after the
    /// run), so the visit stayed due. The client's one job from a route run
    /// (`runID`), at the visit's place (`Place.id`, as `visitForStop`
    /// compares), that no visit has yet, whose run's match day
    /// (`runMatchDay`, the day `visitForStop` would have been asked about) is
    /// the visit's day. A job that doesn't keep its run's day (from before
    /// `ServiceRecord.runDay`), done past midnight, whose own day also has a
    /// visit there with no record of its own is left alone: which of the two
    /// was it? (A visit that day with its own record has its work.) One that
    /// keeps it isn't in doubt: `visitForStop` goes by the same day. None when there
    /// are two or more jobs, or when the visit has its own record already:
    /// completing fills that one. Nor is it one whose stop the helper passed,
    /// billed or not: nobody did that visit then, and a visit done since is
    /// work of its own. Leaving one out only means Done records the work as
    /// Complete does.
    static func routeJob(for visit: ScheduledVisit, in context: ModelContext,
                         calendar: Calendar = .current) -> ServiceRecord? {
        guard record(forKey: visitKey(visit.id), in: context) == nil,
              let client = Self.client(visit.clientID, in: context) else { return nil }
        let place = Place.id(of: client, propertyID: visit.propertyID)
        let jobs = records(ofClient: visit.clientID, in: context).filter { job in
            guard !job.runID.isEmpty, job.visitID.isEmpty, job.propertyID == place,
                  case let runDay = runMatchDay(of: job, in: context),
                  calendar.isDate(runDay, inSameDayAs: visit.scheduledDate),
                  job.takenIn?.passedAs == nil else { return false }
            if job.runDay != nil { return true }
            let ownDay = job.startedAt ?? job.performedAt
            return calendar.isDate(ownDay, inSameDayAs: runDay)
                || visits(ofClient: visit.clientID, at: place, on: ownDay, in: context, calendar: calendar)
                    .allSatisfy { record(forKey: visitKey($0.id), in: context) != nil }
        }
        guard jobs.count == 1 else { return nil }
        return jobs.first
    }

    /// The day the route matched `job`'s work to a visit by (`matchDay`):
    /// the one it keeps (`ServiceRecord.runDay`). A record from before that
    /// was kept has only its run's other records to go by, so it's taken as
    /// the earliest start of any record that run made, for any client (the run's first stop): never earlier than the real start, so
    /// a run begun before midnight whose first stop came after it reads as
    /// the later day. For a job from a run (`runID` set).
    private static func runMatchDay(of job: ServiceRecord, in context: ModelContext) -> Date {
        if let runDay = job.runDay { return runDay }
        let runID = job.runID
        let runRecords = (try? context.fetch(FetchDescriptor<ServiceRecord>(
            predicate: #Predicate { $0.runID == runID }))) ?? []
        let runStart = runRecords.map { $0.startedAt ?? $0.performedAt }.min()
        return matchDay(job.startedAt ?? job.performedAt, runStart)
    }

    private static func client(_ id: String, in context: ModelContext) -> Client? {
        try? context.fetch(FetchDescriptor<Client>()).first { $0.id.uuidString == id }
    }

    // MARK: - Invoices

    /// The invoice `record` is billed on, if it still exists. An ID left by an
    /// invoice deleted some other way (another device, an older PlowR) is
    /// treated as unbilled.
    static func invoice(of record: ServiceRecord, in context: ModelContext) -> Proposal? {
        document(record.invoiceID, in: context).flatMap { $0.isInvoice ? $0 : nil }
    }

    /// Whether `record`'s services are fixed: it's on an invoice and has
    /// services, so it matches that bill. Change the invoice instead.
    static func servicesLocked(_ record: ServiceRecord, in context: ModelContext) -> Bool {
        !record.lines.isEmpty && invoice(of: record, in: context) != nil
    }

    /// Work that goes on a bill and isn't on one yet. The one definition:
    /// an invoice that no longer exists doesn't count.
    static func isUnbilled(_ record: ServiceRecord, in context: ModelContext) -> Bool {
        billingStatus(of: record, in: context) == .notBilled
    }

    /// Where a job stands with billing: the one status Service History shows.
    enum BillingStatus: Equatable {
        case invoiced, notTracked, onHold, noCharge, covered, needsPrice, notBilled
    }

    /// On an invoice; else from before the log (never counted as owed); else
    /// waiting for the owner to look at a helper's job; else no charge; else
    /// covered by a contract (nothing of it charged by the visit); else with a
    /// helper's service that would be charged and has no price; else not
    /// billed yet.
    static func billingStatus(of record: ServiceRecord, in context: ModelContext) -> BillingStatus {
        billingStatus(of: record, invoiced: invoice(of: record, in: context) != nil,
                      charge: charge(of: record, contracts: Contracts.all(in: context)))
    }

    /// The rule itself, given whether the record's invoice exists and what it
    /// charges (`charge(of:contracts:)`): for checking many records against
    /// one lookup of the invoices (`invoiceIDs`) and contracts.
    static func billingStatus(of record: ServiceRecord, invoiced: Bool, charge: [ServiceRecord.Line]) -> BillingStatus {
        let status = billingStatus(of: record, invoiced: invoiced, covered: !record.lines.isEmpty && charge.isEmpty)
        return status == .notBilled && charge.contains { $0.needsPrice == true } ? .needsPrice : status
    }

    /// The same before any price is looked at, given whether a contract covers
    /// all of it. Anything that bills or shows a job's lines asks with its
    /// `charge` instead.
    static func billingStatus(of record: ServiceRecord, invoiced: Bool, covered: Bool) -> BillingStatus {
        if invoiced { return .invoiced }
        if record.source == .beforeLog { return .notTracked }
        if !record.isBillable { return record.isOnHold ? .onHold : .noCharge }
        return covered ? .covered : .notBilled
    }

    /// "1 service needs a price before this job can be billed."
    static func needsPriceText(_ count: Int) -> String {
        count == 1 ? "1 service needs a price before this job can be billed."
            : "\(count) services need a price before this job can be billed."
    }

    /// What a job charges (Contracts.charge): its services as recorded,
    /// unless a contract covers it.
    static func charge(of record: ServiceRecord, contracts: [Contract]) -> [ServiceRecord.Line] {
        Contracts.charge(of: record.lines, under: Contracts.contract(covering: record, among: contracts))
    }

    /// What of a job's `charge` (ServiceLog.charge) is a per-visit contract's
    /// own price: the line the charge adds that isn't one of the job's
    /// services. The client's Default Discount doesn't come off it; the
    /// contract agreed that price.
    static func contractVisitCharge(in charge: [ServiceRecord.Line], of record: ServiceRecord) -> Double {
        charge.filter { !record.lines.contains($0) }.reduce(0) { $0 + $1.price }
    }

    /// The client's Default Discount on a new invoice: their percent of
    /// `discountable` (the subtotal less any contract's own price), to the cent.
    static func clientDiscount(for client: Client, discountable: Double) -> Double {
        let percent = DocumentDraft.clientDiscountPercent(onScreen: nil, onScreenComped: nil,
                                                          saved: client.defaultDiscountPercent,
                                                          savedComped: client.isComped)
        return DocumentDraft.clientDiscount(subtotal: discountable, percent: percent)
    }

    /// What `lines` come to, for a row or a file. nil while a helper's service
    /// among them has no price: the $0 it is kept at isn't one, and the rest
    /// alone isn't the job's.
    static func knownTotal(of lines: [ServiceRecord.Line]) -> Double? {
        lines.contains { $0.needsPrice == true } ? nil : InvoiceLines.roundedToCent(lines.reduce(0) { $0 + $1.price })
    }

    /// A job with services, none of them charged by the visit: a season or
    /// monthly contract covers all of it.
    static func isCovered(_ record: ServiceRecord, contracts: [Contract]) -> Bool {
        !record.lines.isEmpty && charge(of: record, contracts: contracts).isEmpty
    }

    /// The IDs of every invoice (not proposal) there is, looked up once.
    static func invoiceIDs(in context: ModelContext) -> Set<String> {
        invoiceIDs(of: (try? context.fetch(FetchDescriptor<Proposal>())) ?? [])
    }

    /// The same, of documents already read (the Schedule's query).
    static func invoiceIDs(of documents: [Proposal]) -> Set<String> {
        Set(documents.filter(\.isInvoice).map(\.id.uuidString))
    }

    /// Which of `visits` are invoiced: the visit's own invoice exists, or its
    /// job record's does. The sheet's rule (`VisitActions.facts`), worked out
    /// for many visits against one lookup of the invoices (`invoiceIDs`) and
    /// one of the records (`visitRecords`), so the Schedule's rows and the
    /// visit's sheet can't disagree. An ID left by a deleted document, or a
    /// quote's, isn't an invoice.
    static func invoicedVisitIDs(_ visits: [ScheduledVisit], invoiceIDs: Set<String>,
                                 records: [ServiceRecord]) -> Set<UUID> {
        let byKey = Dictionary(grouping: records, by: \.sourceKey)
        return Set(visits.filter { visit in
            if invoiceIDs.contains(visit.proposalID) { return true }
            guard let record = oldest(byKey[visitKey(visit.id)] ?? []) else { return false }
            return invoiceIDs.contains(record.invoiceID)
        }.map(\.id))
    }

    /// The job records of `visits`, in one read.
    static func visitRecords(of visits: [ScheduledVisit], in context: ModelContext) -> [ServiceRecord] {
        guard !visits.isEmpty else { return [] }
        let keys = visits.map { visitKey($0.id) }
        return (try? context.fetch(FetchDescriptor<ServiceRecord>(
            predicate: #Predicate { keys.contains($0.sourceKey) }))) ?? []
    }

    /// Whether a visit's work could go on a new invoice: the one fact the
    /// visit sheet (VisitActions) and its Record Services (the Save menu's
    /// invoice items, Complete & Invoice) both go by, so they never disagree.
    /// With a record, the record decides (`billingStatus == .notBilled`, which
    /// keeps `isBillable` as it was when the work was done: work done while the
    /// client was comped stays unbilled after they aren't). With none yet,
    /// the client decides: completing would record it as billable unless
    /// they're comped. No client on file: nothing bills.
    static func isVisitWorkBillable(recordBilling: BillingStatus?, clientIsComped: Bool?) -> Bool {
        if let recordBilling { return recordBilling == .notBilled }
        guard let clientIsComped else { return false }
        return !clientIsComped
    }

    /// `isVisitWorkBillable(recordBilling:clientIsComped:)` for `visit` as the
    /// store has it now.
    static func isVisitWorkBillable(_ visit: ScheduledVisit, client: Client?, in context: ModelContext) -> Bool {
        let record = record(forKey: visitKey(visit.id), in: context)
        return isVisitWorkBillable(recordBilling: record.map { billingStatus(of: $0, in: context) },
                                   clientIsComped: client?.isComped)
    }

    /// The invoice made for `visit` (Schedule → Invoice), if it exists and
    /// is an invoice, not a proposal.
    static func invoice(ofVisit visit: ScheduledVisit, in context: ModelContext) -> Proposal? {
        document(visit.proposalID, in: context).flatMap { $0.isInvoice ? $0 : nil }
    }

    private static func document(_ id: String, in context: ModelContext) -> Proposal? {
        guard !id.isEmpty else { return nil }
        return try? context.fetch(FetchDescriptor<Proposal>()).first { $0.id.uuidString == id }
    }

    /// A record for `visit` is billed on the invoice already made for the
    /// visit (Schedule → Invoice can come before the work is done).
    private static func billFromVisit(_ record: ServiceRecord, _ visit: ScheduledVisit, in context: ModelContext) {
        guard invoice(of: record, in: context) == nil, let invoice = invoice(ofVisit: visit, in: context) else { return }
        record.invoiceID = invoice.id.uuidString
    }

    /// `record` for `visit`'s work, done for `client`: who and where (the
    /// visit's address), when, the visit's expected services priced for the
    /// property, and the invoice made for the visit if there is one.
    /// Completing a visit and copying in one done before the log both fill a
    /// record through here, so the two can't differ. `catalog` and
    /// `documents` are for a caller filling many at once.
    private static func fill(_ record: ServiceRecord, from visit: ScheduledVisit, client: Client, performedAt: Date,
                             catalog: [ServiceItem]? = nil, documents: [String: Proposal]? = nil,
                             in context: ModelContext) {
        record.clientName = client.name
        record.propertyID = Place.id(of: client, propertyID: visit.propertyID)
        record.propertyAddress = visit.clientAddress
        record.performedAt = performedAt
        record.visitID = visit.id.uuidString
        visit.serviceLogged = true
        if record.lines.isEmpty {
            record.lines = lines(for: visit.expectedServiceIDs, client: client, propertyID: visit.propertyID,
                                 multiplier: visit.priceMultiplier, catalog: catalog, in: context)
        }
        if let documents {
            if record.invoiceID.isEmpty, let invoice = documents[visit.proposalID], invoice.isInvoice {
                record.invoiceID = invoice.id.uuidString
            }
        } else {
            billFromVisit(record, visit, in: context)
        }
    }

    // MARK: - Record Services

    /// Saves what Record Services has for `stop` into its record (the same
    /// one completing the stop fills in): the services at the prices on
    /// screen, custom items, notes. The stop keeps the service IDs too, for
    /// the route screen's "N recorded". A record already on an invoice keeps
    /// its services, so it still matches the bill; notes still change. (One
    /// with no services yet, billed on an invoice made for its visit before
    /// the work, takes them: it matches no bill without them.)
    @discardableResult
    static func saveRecording(_ recording: StopRecording, notes: String, for stop: RouteStop, of client: Client,
                              run: UUID, operatorID: String, startedAt: Date, runDay: Date? = nil,
                              in context: ModelContext) -> ServiceRecord {
        let (record, _) = recordForStop(stop, of: client, run: run, operatorID: operatorID,
                                        startedAt: startedAt, runDay: runDay, in: context)
        stop.completedNotes = notes
        guard write(recording, notes: notes, to: record, locked: servicesLocked(record, in: context), in: context)
        else { return record }
        stop.completedServiceIDs = recording.services.map(\.id).filter { recording.selectedIDs.contains($0) }
        return record
    }

    /// Saves what Record Services has for `visit` (tapped on the Schedule or
    /// Home) into its `visit:<id>` record, the one Complete and a route stop
    /// sharing the visit write. A scheduled visit is completed first, through
    /// `complete`, so its status, series, `serviceLogged` and invoice are
    /// exactly as Complete leaves them; saving again doesn't complete it
    /// again. A completed one keeps its record (a route stop's keeps its
    /// times, route and source), or gets one as Complete would make it.
    /// Then the record is written as `saveRecording` writes a stop's: notes
    /// always; services unless they were already on an invoice before this
    /// save (lines Complete just filled in, on an invoice made for the visit
    /// beforehand, aren't the bill's: the recording replaces them).
    @discardableResult
    static func saveVisitRecording(_ recording: StopRecording, notes: String, for visit: ScheduledVisit,
                                   client: Client, operatorID: String, now: Date = .now,
                                   in context: ModelContext) -> ServiceRecord {
        let key = visitKey(visit.id)
        let lockedBefore = record(forKey: key, in: context).map { servicesLocked($0, in: context) } ?? false
        let record: ServiceRecord
        if visit.status == .scheduled,
           let completed = complete(visit, among: series(of: visit, in: context), in: context, now: now) {
            record = completed
        } else {
            let made = Self.record(forKey: key, source: .visit, operatorID: operatorID, client: client, in: context)
            record = made.record
            if made.isNew {
                fill(record, from: visit, client: client,
                     performedAt: min(visit.scheduledDate, visit.completedAt ?? now), in: context)
            }
        }
        write(recording, notes: notes, to: record, locked: lockedBefore, in: context)
        return record
    }

    /// Record Services' tail, for a stop and a visit alike: the notes, then,
    /// unless the services are `locked` (on an invoice), a stale invoice
    /// cleared and the lines on screen. False when locked.
    @discardableResult
    private static func write(_ recording: StopRecording, notes: String, to record: ServiceRecord, locked: Bool,
                              in context: ModelContext) -> Bool {
        record.notes = notes
        if locked { return false }
        if invoice(of: record, in: context) == nil { record.invoiceID = "" }
        // Only when they differ: written again equal (a photo-only save),
        // the encoded lines can come out in another order, a change that
        // iCloud would sync for nothing.
        let lines = recording.recordLines
        if record.lines != lines { record.lines = lines }
        return true
    }

    /// The record behind an open Record Services, as the sheet opened.
    enum Opened {
        case notThere
        case was(ServiceRecord.Fields)

        init(_ record: ServiceRecord?) { self = record.map { .was(ServiceRecord.Fields(of: $0)) } ?? .notThere }
    }

    /// Whether `record` has been put on hold since Record Services opened: the
    /// owner hasn't seen why, so nothing is invoiced for it yet.
    static func hasUnseenHold(_ record: ServiceRecord, since opened: Opened) -> Bool {
        switch opened {
        case .was(let fields): record.hasUnseenHold(since: fields)
        case .notThere: !ServiceRecord.openHolds(record.crewReviewRaw).isEmpty
        }
    }

    /// What came in of a helper's report since Record Services opened is taken
    /// in over what the sheet saved, as `update` does for the job's page, so
    /// neither is lost unsaid. After the sheet's invoice is made: the services
    /// of a job on one stay, and what the helper has besides is pointed out.
    static func takeInReport(on record: ServiceRecord, since opened: Opened) {
        let versions: (old: CrewTakenIn, new: CrewTakenIn)?
        switch opened {
        case .was(let fields): versions = record.reportTakenIn(since: fields)
        case .notThere:
            versions = record.crewReportID.isEmpty ? nil : record.takenIn.map {
                (CrewTakenIn(revision: -1, startedAt: $0.startedAt, finishedAt: $0.finishedAt, minutes: $0.minutes), $0)
            }
        }
        guard let versions else { return }
        record.takeWork(versions.new, over: versions.old, isBilled: !record.invoiceID.isEmpty)
    }

    /// Record Services' invoice for `record`: `recording`'s lines under
    /// `contract` (the one covering the stop), with that contract's own
    /// price kept out of the client's discount. The screen calls only this,
    /// so the lines and the price kept out can't disagree. nil: nothing to bill.
    @discardableResult
    static func invoice(_ record: ServiceRecord, recording: StopRecording, under contract: Contract?, client: Client,
                        operatorID: String, notes: String, now: Date = .now, in context: ModelContext) -> Proposal? {
        let lines = recording.invoiceLines(under: contract)
        guard !lines.isEmpty else { return nil }
        return invoice(record, lines: lines, contractCharge: recording.contractCharge(under: contract), client: client,
                       operatorID: operatorID, notes: notes, now: now, in: context)
    }

    /// A draft invoice for `record`'s work, from Record Services' lines, and
    /// the record marked as billed on it. The record's visit, if it has one,
    /// is linked to the invoice too, as Schedule → Invoice links them, so the
    /// Schedule doesn't offer to invoice it again. `contractCharge`: the
    /// per-visit contract's price among `lines` (StopRecording.contractCharge),
    /// not discounted.
    @discardableResult
    static func invoice(_ record: ServiceRecord, lines: [InvoiceLines.Line], contractCharge: Double,
                        client: Client, operatorID: String,
                        notes: String, now: Date = .now, in context: ModelContext) -> Proposal {
        let items = lines.enumerated().map { index, line in
            let item = ProposalLineItem(serviceName: line.serviceName, zoneLabel: line.zoneLabel,
                                        quantity: line.quantity, unitType: line.unitType,
                                        unitPrice: line.unitPrice, sortOrder: index)
            item.lineTotal = line.lineTotal
            return item
        }
        let subtotal = items.reduce(0) { $0 + $1.lineTotal }
        let proposal = newDraftInvoice(for: client, items: items, operatorID: operatorID, notes: notes,
                                       discountableSubtotal: max(0, subtotal - contractCharge), now: now, in: context)
        record.invoiceID = proposal.id.uuidString
        if let visit = scheduledVisit(record.visitID, in: context) {
            proposal.visitID = visit.id.uuidString
            link(visit, to: proposal, in: context)
        }
        return proposal
    }

    /// A new document with `proposal`'s lines and terms (Duplicate). A new
    /// document, not a revision: a tax-exempt client's starts at 0%, as any
    /// new one does, though the source was taxed.
    @discardableResult
    static func duplicate(_ proposal: Proposal, for client: Client, in context: ModelContext) -> Proposal {
        let copy = Proposal(operatorID: proposal.operatorID, client: client)
        copy.notes = proposal.notes
        copy.disclaimer = proposal.disclaimer
        copy.discountAmount = proposal.discountAmount
        copy.taxRate = DocumentDraft.startingTaxRate(rate: proposal.taxRate, taxExempt: client.taxExempt)
        copy.validUntil = proposal.validUntil
        let lineItemCopies = proposal.makeLineItemCopies()
        lineItemCopies.forEach { context.insert($0) }
        copy.lineItems = lineItemCopies
        context.insert(copy)
        return copy
    }

    /// A new draft invoice for `client` with `items`: the next number, due on
    /// the business's terms (InvoiceTerms). Record Services and Bill
    /// Unbilled Work both make invoices through here, so they can't differ.
    /// The client's Default Discount comes off, as on any new document, but
    /// only off `discountableSubtotal` (nil: every item): a contract's own
    /// price (an installment, a per-visit charge) is the one it agreed.
    /// `taxRate` (a contract's payment, Contracts.taxRate) replaces the
    /// business's rate and the client's exemption, already applied.
    static func newDraftInvoice(for client: Client, items: [ProposalLineItem], operatorID: String,
                                notes: String = "", discountableSubtotal: Double? = nil, taxRate: Double? = nil,
                                now: Date, in context: ModelContext) -> Proposal {
        let proposal = Proposal(operatorID: operatorID, client: client)
        proposal.invoiceNumber = InvoiceNumbering.next(operatorID: operatorID, in: context)
        InvoiceDates.dateNew(proposal, now: now)
        let profile = BusinessProfiles.current((try? context.fetch(FetchDescriptor<BusinessProfile>())) ?? [], operatorID: operatorID)
        proposal.invoiceDueDate = InvoiceTerms.dueDate(from: now, profile: profile)
        proposal.disclaimer = profile?.defaultDisclaimer ?? ""
        // The business's sales tax, as on every new document, unless the
        // client is tax exempt.
        proposal.taxRate = taxRate ?? DocumentDraft.startingTaxRate(rate: profile?.defaultTaxRate, taxExempt: client.taxExempt)
        proposal.discountAmount = clientDiscount(
            for: client, discountable: discountableSubtotal ?? items.reduce(0) { $0 + $1.lineTotal })
        if !notes.isEmpty { proposal.notes = notes }
        items.forEach { context.insert($0) }
        proposal.lineItems = items
        context.insert(proposal)
        return proposal
    }

    /// `visit` is on `proposal` now, unless it's on another document that
    /// still exists, so the Schedule doesn't offer to invoice it again.
    static func link(_ visit: ScheduledVisit, to proposal: Proposal, in context: ModelContext) {
        if document(visit.proposalID, in: context) == nil { visit.proposalID = proposal.id.uuidString }
    }

    /// After an invoice was made for a scheduled visit: the visit's record,
    /// if it has one, is billed on it. (One made later is billed when it's
    /// made: `billFromVisit`.)
    static func markVisitInvoiced(visitID: String, invoice: Proposal, in context: ModelContext) {
        guard invoice.isInvoice, let id = UUID(uuidString: visitID),
              let record = record(forKey: visitKey(id), in: context),
              self.invoice(of: record, in: context) == nil else { return }
        record.invoiceID = invoice.id.uuidString
    }

    /// A revision of `original`: a copy with the next revision number, due on
    /// the business's terms from today, that takes over its billing (`moveBilling`). The client's
    /// page and the document's page both revise through here; they used to
    /// each have their own copy of this.
    @discardableResult
    static func revise(_ original: Proposal, client: Client, now: Date = .now, in context: ModelContext) -> Proposal {
        let revision = Proposal(operatorID: original.operatorID, client: client)
        revision.invoiceNumber = InvoiceNumbering.nextRevision(of: original.invoiceNumber,
                                                               operatorID: original.operatorID, in: context)
        revision.revisionOf = original.invoiceNumber
        InvoiceDates.dateNew(revision, now: now)
        revision.discountAmount = original.discountAmount
        revision.taxRate = original.taxRate
        revision.disclaimer = original.disclaimer
        revision.notes = original.notes
        revision.invoiceDueDate = InvoiceTerms.dueDate(from: now, operatorID: original.operatorID, in: context)
        let copies = original.makeLineItemCopies()
        copies.forEach { context.insert($0) }
        revision.lineItems = copies
        context.insert(revision)
        moveBilling(from: original, to: revision, in: context)
        movePayments(from: original, to: revision, in: context)
        // The revision replaces it: kept as a record, owing nothing. Its work
        // went to the revision above, so there's none to give back.
        InvoiceRecords.void(original, note: InvoiceRecords.revisedNote(revision.invoiceNumber), now: now,
                            in: context, releasesWork: false)
        return revision
    }

    /// What the client paid on `original` is paid on its revision, so a
    /// revision never bills again what was paid (pre-launch review,
    /// 2026-10-10). One marked paid before payments were kept (no Payment
    /// for some or all of it) becomes a payment of what that came to, on the
    /// day it was marked paid.
    static func movePayments(from original: Proposal, to revision: Proposal, in context: ModelContext) {
        let payments = (original.payments ?? []).filter { !$0.isDeleted }
        InvoiceRecords.recordImpliedPayment(of: original, onto: revision, in: context)
        for payment in payments { payment.invoice = revision }
        // Client credit used on it pays the revision too.
        ClientCredits.move(from: original, to: revision)
        Payments.settle(revision, in: context)
    }

    /// A revision replaces `original`: the work billed on the original, and
    /// the visit it was made for, go to the revision, so deleting the
    /// superseded original neither unbills the work nor frees the visit to
    /// be invoiced again.
    static func moveBilling(from original: Proposal, to revision: Proposal, in context: ModelContext) {
        for record in billed(on: original, in: context) { record.invoiceID = revision.id.uuidString }
        for visit in linkedVisits(to: original, in: context) { visit.proposalID = revision.id.uuidString }
        if revision.visitID.isEmpty { revision.visitID = original.visitID }
        // A contract payment's revision is still that payment.
        revision.contractID = original.contractID
        revision.installmentIndex = original.installmentIndex
    }

    private static func linkedVisits(to document: Proposal, in context: ModelContext) -> [ScheduledVisit] {
        let id = document.id.uuidString
        return (try? context.fetch(FetchDescriptor<ScheduledVisit>(predicate: #Predicate { $0.proposalID == id }))) ?? []
    }

    /// Deletes `document`. The work billed on it, and a visit linked to it,
    /// go to the other revision if it was revised on two devices
    /// (`InvoiceRevisions`), or back to the original if it's a revision whose
    /// original still exists; otherwise the work is unbilled again and the visit can be
    /// invoiced again from the Schedule, and a contract payment it billed is
    /// due again (`InvoiceRecords.givePaymentBack`).
    static func delete(_ document: Proposal, in context: ModelContext) {
        // Revised on two devices: the other revision replaces the original,
        // so it takes the work, and the original stays void.
        let otherRevision = InvoiceRevisions.otherRevision(of: document, in: context)
            .flatMap { InvoiceRevisions.canHandOver(document, to: $0) ? $0 : nil }
        // Two invoices can share the number (sent from two devices): the one
        // whose void names this revision is its original.
        let originals = document.revisionOf.isEmpty || otherRevision != nil ? []
            : ((try? context.fetch(FetchDescriptor<Proposal>())) ?? [])
            .filter { $0.invoiceNumber == document.revisionOf && $0.operatorID == document.operatorID
                && $0.id != document.id }
        let original = originals.first { $0.voidNote == InvoiceRecords.revisedNote(document.invoiceNumber) }
            ?? originals.first { $0.clientID == document.clientID } ?? originals.first
        let replacement = (otherRevision ?? original)?.id.uuidString ?? ""
        for record in billed(on: document, in: context) { record.invoiceID = replacement }
        for visit in linkedVisits(to: document, in: context) { visit.proposalID = replacement }
        // A revision taken back before it went out: its original is owed again.
        // It hands back the client credit it took over, which would
        // otherwise go with it (deleted with it: the client's again).
        if otherRevision == nil, let original = InvoiceRecords.restoreOriginal(of: document, in: context) {
            ClientCredits.move(from: document, to: original)
            Payments.settle(original, in: context)
        }
        // A contract payment's draft: the payment is due again, unless an
        // invoice that isn't void (the restored original, another copy)
        // still bills it.
        InvoiceRecords.givePaymentBack(of: document, in: context)
        context.delete(document)
    }

    /// A voided invoice's work back to billable: the jobs billed on it and
    /// the visit it was made for (InvoiceRecords.void).
    static func releaseBilling(of invoice: Proposal, in context: ModelContext) {
        for record in billed(on: invoice, in: context) { record.invoiceID = "" }
        for visit in linkedVisits(to: invoice, in: context) { visit.proposalID = "" }
    }

    private static func billed(on document: Proposal, in context: ModelContext) -> [ServiceRecord] {
        let id = document.id.uuidString
        return (try? context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.invoiceID == id }))) ?? []
    }

    // MARK: - A client's Service History

    /// The most a job's Minutes on Site can be: about a week.
    static let maxMinutes: Double = 10_000

    /// The Minutes on Site field (a job's page, Log Work): 0 when empty, the
    /// minutes typed (whole or decimal, a decimal comma as DecimalText reads
    /// it), or nil when it can't be read, and then the screen says so and
    /// won't save. It used to read anything else as 0, so "45 min" or "1:30"
    /// lost the time unseen.
    static func readMinutes(_ typed: String, locale: Locale = .current) -> Double? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return 0 }
        guard let value = DecimalText.number(text, locale: locale), value >= 0, value < maxMinutes else { return nil }
        return value
    }

    /// GPS's time on site (ProofOfService.timeOnSite) at each stop in one
    /// run's records, by stop ID, from a stop's oldest record as runRecord
    /// picks. A stop GPS didn't see both arrive and leave at is left out.
    static func timesOnSite(_ runRecords: [ServiceRecord]) -> [UUID: TimeInterval] {
        var result: [UUID: TimeInterval] = [:]
        for (stopID, copies) in Dictionary(grouping: runRecords, by: \.stopID) {
            guard let id = UUID(uuidString: stopID), let record = oldest(copies),
                  let onSite = ProofOfService.timeOnSite(of: record) else { continue }
            result[id] = onSite
        }
        return result
    }

    /// What a Minutes on Site field saves, or nil when it can't be saved.
    /// `asLoaded`: the field as it opened, which shows `recorded` to the
    /// whole minute; left so (or typed back), the exact `recorded` is kept.
    /// Log Work opens empty with nothing recorded.
    static func minutesToSave(typed: String, asLoaded: String = "", recorded: Double = 0,
                              locale: Locale = .current) -> Double? {
        typed == asLoaded ? recorded : readMinutes(typed, locale: locale)
    }

    /// Which basis a record's minutes have (StopMinutes.basis); nil when it
    /// isn't a route stop's.
    static func minutesBasis(of record: ServiceRecord) -> StopMinutes.Basis? {
        StopMinutes.basis(source: record.source, arrivedAt: record.arrivedAt, performedAt: record.performedAt,
                          minutes: record.minutes)
    }

    /// The minutes field's label (a job's page, Log Work). Not "on site": a
    /// route stop's minutes can include the drive there.
    static let minutesLabel = "Minutes"

    /// What a route stop's minutes were counted from, on its job's page
    /// (`minutesBasis`): nil for a record that isn't a route stop's.
    static func minutesBasisNote(of record: ServiceRecord) -> String? {
        switch minutesBasis(of: record) {
        case .fromArrival: return "Counted from GPS arrival to when the stop was done."
        case .includesTravel:
            // Only when the minutes still are start to done: minutes typed
            // or a Done time moved by hand are the user's, from neither.
            guard let started = record.startedAt,
                  abs(record.minutes * 60 - record.performedAt.timeIntervalSince(started)) <= StopMinutes.tolerance
            else { return nil }
            return "Counted from when the stop became the current stop to when it was done, so it includes the drive there."
        case nil: return nil
        }
    }

    /// A client's average minutes a visit (the client page, the visit
    /// summary). Not "on site": a route stop's minutes can include the drive.
    static let averageTimeLabel = "Average Time"

    /// The season's minutes added up (Client Stats, the Season Report). They
    /// mix route stops counted from GPS arrival, route stops that include the
    /// drive there and jobs logged by hand, so they're time at stops, not
    /// time on site.
    static let totalTimeLabel = "Total time at stops"

    /// The Season Report's line: "2h 5m total time at stops", "45 min total time at stops".
    static func totalTimeText(minutes: Double) -> String {
        durationText(minutes: minutes) + " total time at stops"
    }

    /// Minutes as a duration alone: "2h 5m", "45 min" (the Work Log's Time
    /// total, under its own label).
    static func durationText(minutes: Double) -> String {
        let h = Int(minutes) / 60, m = Int(minutes) % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m) min"
    }

    /// What leaving a job's page says when it can't be saved: the prices
    /// that can't be read, then the minutes; empty when it can be.
    static func cantSaveMessage(unreadableFields fields: [String], minutesReadable: Bool) -> String {
        [fields.isEmpty ? nil : DocumentDraft.unreadableMessage(fields),
         minutesReadable ? nil : unreadableMinutesMessage]
            .compactMap { $0 }.joined(separator: " ")
    }

    static let unreadableMinutesMessage = "Can't read Minutes: type a number of minutes, such as 45."

    /// Work done off a route or a visit, logged from the client's Service
    /// History, at the client's address.
    /// Not dated in the future: it's work done.
    @discardableResult
    static func logWork(_ recording: StopRecording, notes: String, performedAt: Date, minutes: Double,
                        for client: Client, at propertyID: String = "", operatorID: String, now: Date = .now,
                        in context: ModelContext) -> ServiceRecord {
        let record = record(forKey: "manual:\(UUID().uuidString)", source: .manual, operatorID: operatorID,
                            client: client, in: context).record
        record.clientName = client.name
        // At the place chosen: the client's own address, or a property.
        record.propertyID = Place.id(of: client, propertyID: propertyID)
        record.propertyAddress = Place.of(client, propertyID: propertyID)?.address ?? client.address
        record.performedAt = min(performedAt, now)
        record.minutes = max(0, minutes)
        record.lines = recording.recordLines
        record.notes = notes
        return record
    }

    /// Changes made on a record's own page. While it's on an invoice its
    /// services (`servicesLocked`) and whether it's billable stay as they
    /// are: they're what the bill says. Change the invoice instead. Never
    /// dated in the future.
    ///
    /// `opened`: the record as the page opened. A helper's job can change
    /// under an open page: what came in meanwhile is taken in over the edits,
    /// as if they had been made first, so neither is lost unsaid.
    static func update(_ record: ServiceRecord, lines: [ServiceRecord.Line], notes: String, performedAt: Date,
                       minutes: Double, isBillable: Bool, opened: ServiceRecord.Fields? = nil, now: Date = .now,
                       in context: ModelContext) {
        let isInvoiced = invoice(of: record, in: context) != nil
        let arrived = opened.flatMap { record.reportTakenIn(since: $0) }
        let isTurnedOff = opened.map { $0.isBillable && !isBillable } ?? false
        let isBillable = opened.map { record.isBillable(chosen: isBillable, opened: $0) } ?? isBillable
        var isBilledAfterPass = false
        record.notes = notes
        record.performedAt = min(performedAt, now)
        record.minutes = max(0, minutes)
        if !servicesLocked(record, in: context) { record.lines = lines }
        // As the owner set it, a helper's line with no price or not: that job
        // isn't billed until it has one (`BillingStatus.needsPrice`). Changed,
        // it is their answer to whatever held it, and to whatever may.
        if !isInvoiced {
            if isBillable != record.isBillable {
                let other = record.hasCrewData ? CrewTwoPeople.other(than: record, in: context) : nil
                record.answerAll(bill: isBillable)
                record.nameAnswer(beside: other)
                isBilledAfterPass = isBillable && record.takenIn?.passedAs != nil
            } else if isTurnedOff {
                // Put on hold meanwhile. A helper's job says itself that it
                // isn't billed after that; the business's own has only the
                // owner's answer to say it (`dropHold`).
                if record.takenIn == nil { record.answerAll(bill: false) } else { record.setBillsOnceAnswered(false) }
            }
        }
        if let arrived { record.takeWork(arrived.new, over: arrived.old, isBilled: !record.invoiceID.isEmpty) }
        if isBilledAfterPass { takeVisitAfterPass(for: CrewWork.copies(of: record, in: context), answered: record, in: context) }
    }

    /// Deletes `record`, unless it's on an invoice: delete the invoice first,
    /// or the bill would name work the log no longer has. Its photos stay in
    /// the client's gallery. True if it was deleted.
    /// `evenIfInvoiced`: for Undo after Complete Stop only, taking back a
    /// record completing made and billed on the invoice already made for its
    /// visit (billFromVisit): the invoice is the visit's, and stays.
    @discardableResult
    static func deleteRecord(_ record: ServiceRecord, in context: ModelContext, evenIfInvoiced: Bool = false) -> Bool {
        guard evenIfInvoiced || invoice(of: record, in: context) == nil else { return false }
        CrewRemovals.note(record, in: context)
        for photo in photos(of: record, in: context) { photo.recordID = "" }
        context.delete(record)
        return true
    }

    /// The photos taken for `record`'s work, oldest first.
    static func photos(of record: ServiceRecord, in context: ModelContext) -> [StopPhoto] {
        let id = record.id.uuidString
        let descriptor = FetchDescriptor<StopPhoto>(predicate: #Predicate { $0.recordID == id })
        return StopPhoto.ordered((try? context.fetch(descriptor)) ?? [])
    }

    /// The operator's active services, in catalog order, as the Service Log
    /// forms list them.
    static func activeServices(_ all: [ServiceItem], operatorID: String) -> [StopRecording.Service] {
        all.filter { $0.operatorID == operatorID && $0.isActive }
            .sorted { catalogOrder($0, $1) }
            .map { .init(id: $0.id.uuidString, name: $0.name, unitType: $0.unitType, pricePerUnit: $0.pricePerUnit) }
    }

    /// The catalog's order: by `sortOrder`, then by ID, so two services
    /// with the same place come out the same way every time. Record Services
    /// (`activeServices`) and a stop's catalog prices (`lines(for:)`) both
    /// sort with it, so the route screen's one tap and Add Expected + Save
    /// give their lines in the same order.
    static func catalogOrder(_ a: ServiceItem, _ b: ServiceItem) -> Bool {
        a.sortOrder != b.sortOrder ? a.sortOrder < b.sortOrder : a.id.uuidString < b.id.uuidString
    }

    /// What a record's work adds up to.
    static func total(of record: ServiceRecord) -> Double {
        InvoiceLines.roundedToCent(record.lines.reduce(0) { $0 + $1.price })
    }

    // MARK: - Keeping the log whole

    /// How many visits one backfill pass handles before saving: a launch cut
    /// short keeps what's done, and the app gets the main thread back
    /// between passes.
    static let backfillBatch = 200

    /// Visits completed without a Service Log record get one, so a client's
    /// Service History starts with the work already done: visits completed
    /// before the log existed, or on a device still running an older PlowR.
    /// Each is a `.beforeLog` record, "Billing Not Tracked": PlowR can only
    /// tell such work was billed if the invoice was made for the visit
    /// (Schedule → Invoice), so it's never counted as owed (Joe's call).
    ///
    /// Each visit's synced `serviceLogged` mark says it's been done, so it's
    /// done once per visit, on whichever device gets there first, and a job
    /// the user deleted is never made again. Dated when the visit was due (or
    /// completed, if earlier), priced at today's catalog prices (the prices
    /// then weren't kept). A visit whose client isn't on this device yet
    /// waits for a later launch. (Route runs from before the log can't be
    /// recovered: each run wiped the one before.)
    ///
    /// One pass: up to `limit` visits, then a save. Returns how many visits
    /// it handled (0: nothing left, or the save failed) and how many records
    /// it made. Run it on a context of its own: a failed save rolls back.
    @discardableResult
    static func backfillCompletedVisits(in context: ModelContext,
                                        limit: Int = backfillBatch) -> (handled: Int, made: Int) {
        let completed = VisitStatus.completed.rawValue
        guard let unlogged = try? context.fetch(FetchDescriptor<ScheduledVisit>(
                  predicate: #Predicate { $0.statusRaw == completed && !$0.serviceLogged })),
              !unlogged.isEmpty,
              let clients = try? context.fetch(FetchDescriptor<Client>()) else { return (0, 0) }
        let clientsByID = Dictionary(clients.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        // Visits of a client not on this device (yet, or deleted keeping the
        // records) wait; with none to do, nothing more is fetched.
        let visits = unlogged.filter { clientsByID[$0.clientID] != nil }.prefix(max(1, limit))
        guard !visits.isEmpty, let existing = try? context.fetch(FetchDescriptor<ServiceRecord>()) else { return (0, 0) }
        // Looked up once per pass, not per visit.
        let logged = Set(existing.map(\.sourceKey))
        let catalog = (try? context.fetch(FetchDescriptor<ServiceItem>())) ?? []
        let documents = Dictionary(((try? context.fetch(FetchDescriptor<Proposal>())) ?? [])
            .map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        var made = 0
        for visit in visits {
            guard let client = clientsByID[visit.clientID] else { continue }
            let key = visitKey(visit.id)
            if logged.contains(key) {
                visit.serviceLogged = true
            } else {
                let record = newRecord(forKey: key, source: .beforeLog, operatorID: visit.operatorID,
                                       client: client, in: context)
                fill(record, from: visit, client: client,
                     performedAt: min(visit.scheduledDate, visit.completedAt ?? visit.scheduledDate),
                     catalog: catalog, documents: documents, in: context)
                made += 1
            }
        }
        return save(context) ? (visits.count, made) : (0, 0)
    }

    /// Every backfill pass there is to do, on a context of its own, giving
    /// the main thread back between passes. For launch.
    static func backfillAll(in container: ModelContainer) async {
        let context = ModelContext(container)
        await Task.yield()
        while backfillCompletedVisits(in: context).handled > 0 {
            await Task.yield()
        }
    }

    /// Jobs copied in before their visit's invoice or the catalog had arrived
    /// from iCloud (or invoiced since, on an older PlowR) catch up: the
    /// visit's invoice, and its expected services if the job has none. Runs
    /// after each iCloud import. Saves only if anything changed; returns how
    /// many jobs it updated.
    @discardableResult
    static func linkEarlierVisits(in context: ModelContext) -> Int {
        let beforeLog = ServiceRecordSource.beforeLog.rawValue
        guard let records = try? context.fetch(FetchDescriptor<ServiceRecord>(
                  predicate: #Predicate { $0.sourceRaw == beforeLog })), !records.isEmpty,
              let visits = try? context.fetch(FetchDescriptor<ScheduledVisit>()),
              let clients = try? context.fetch(FetchDescriptor<Client>()) else { return 0 }
        let visitsByID = Dictionary(visits.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        let clientsByID = Dictionary(clients.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        var updated = 0
        for record in records {
            guard let visit = visitsByID[record.visitID] else { continue }
            var changed = false
            if invoice(of: record, in: context) == nil, let invoice = invoice(ofVisit: visit, in: context),
               record.invoiceID != invoice.id.uuidString {
                record.invoiceID = invoice.id.uuidString
                changed = true
            }
            if record.lines.isEmpty, !visit.expectedServiceIDs.isEmpty, let client = clientsByID[record.clientID] {
                let lines = lines(for: visit.expectedServiceIDs, client: client, propertyID: visit.propertyID,
                                  multiplier: visit.priceMultiplier, in: context)
                if !lines.isEmpty {
                    record.lines = lines
                    changed = true
                }
            }
            if changed { updated += 1 }
        }
        if updated > 0 { try? context.save() }
        return updated
    }

    /// Saves, or leaves nothing half-made to be saved with the user's next change.
    private static func save(_ context: ModelContext) -> Bool {
        do {
            try context.save()
            return true
        } catch {
            context.rollback()
            return false
        }
    }

    /// How long a duplicate is left before it's merged: long enough for the
    /// day's route to finish writing to it. Merged sooner, a photo or the
    /// stop's times saved to it on a device that hasn't heard of the merge
    /// yet would land on a deleted record.
    static let mergeAfter: TimeInterval = 24 * 3_600

    /// Merges records of the same work: two devices that each recorded it
    /// before syncing (CloudKit can't enforce a unique key) each made one.
    /// The oldest stays (the one `record(forKey:)` has been updating) and
    /// takes from the others what it lacks: an invoice together with the
    /// services it billed; the services a route recorded, over a visit's
    /// expected ones (or over a visit record's services edited by hand: the
    /// merge can't tell those apart); notes; the route's times and GPS
    /// arrival and departure; the client the owner chose on one of them, if it
    /// has none (never over one it has). Their photos
    /// move to it.
    /// A copy is merged only once it's `mergeAfter` old, and never when both
    /// are on different invoices: that double bill is real and stays in
    /// sight. (Work logged by hand has a key of its own each time, so it
    /// never merges.) Which records are copies: `jobs(_:)`.
    /// Saves only if anything merged; returns how many went.
    @discardableResult
    static func mergeDuplicates(in context: ModelContext, now: Date = .now) -> Int {
        guard let all = try? context.fetch(FetchDescriptor<ServiceRecord>()) else { return 0 }
        let pairs = jobs(all).filter { $0.count > 1 }.flatMap { copies in
            let sorted = copies.sorted { isOlder($0, than: $1) }
            return sorted.dropFirst().map { (survivor: sorted[0], record: $0) }
        }
        var merged = 0
        for (survivor, record) in pairs {
            guard now.timeIntervalSince(record.createdAt) >= mergeAfter else { continue }
            let survivorInvoice = invoice(of: survivor, in: context)
            let copyInvoice = invoice(of: record, in: context)
            if let survivorInvoice, let copyInvoice, survivorInvoice.id != copyInvoice.id { continue }
            let linesBefore = survivor.lines
            // A helper's job on an invoice still on its way from iCloud: this
            // copy may be the only one that says so.
            let isBilledOnCopy = copyInvoice != nil || survivor.invoiceID.isEmpty && !record.invoiceID.isEmpty
                && (survivor.hasCrewData || record.hasCrewData)
            if survivorInvoice == nil, isBilledOnCopy {
                survivor.invoiceID = record.invoiceID
                // Billed lines win: the survivor must match the bill it takes.
                // An invoice with no services on the copy (made ahead, for the
                // visit) bills whatever the survivor recorded.
                if !record.lines.isEmpty { survivor.servicesData = record.servicesData }
            } else if !servicesLocked(survivor, in: context), !record.lines.isEmpty,
                      survivor.lines.isEmpty || (survivor.startedAt == nil && record.startedAt != nil) {
                survivor.servicesData = record.servicesData
            }
            // Work that was tracked (from a route or the Schedule) wins over a
            // copy made before the log: which device was quicker mustn't
            // decide whether it's owed.
            if survivor.source == .beforeLog, record.source != .beforeLog { survivor.source = record.source }
            if survivor.notes.isEmpty { survivor.notes = record.notes }
            if survivor.startedAt == nil, let started = record.startedAt {
                survivor.source = .route
                survivor.startedAt = started
                survivor.performedAt = record.performedAt
                survivor.minutes = record.minutes
            }
            // GPS arrival and departure: only the crew's copy has them.
            if survivor.arrivedAt == nil { survivor.arrivedAt = record.arrivedAt }
            if survivor.leftAt == nil { survivor.leftAt = record.leftAt }
            if survivor.runID.isEmpty {
                survivor.runID = record.runID
                survivor.runDay = record.runDay
                survivor.stopID = record.stopID
                survivor.routeID = record.routeID
                survivor.routeName = record.routeName
            }
            // One device had the day's visit and the other didn't: the job is
            // that visit's, so ticking it off later finds it.
            if survivor.visitID.isEmpty, !record.visitID.isEmpty, survivor.sourceKey != record.sourceKey {
                survivor.sourceKey = record.sourceKey
                survivor.visitID = record.visitID
            }
            // By the ID alone: the invoice itself may still be on its way.
            let isBilled = !survivor.invoiceID.isEmpty || !record.invoiceID.isEmpty
            let takesClient = survivor.clientID.isEmpty && !record.clientID.isEmpty
            survivor.takeCrewWork(from: record, having: linesBefore, isBilled: isBilled)
            if takesClient { survivor.takeClient(from: record, isBilled: isBilled) }
            for photo in photos(of: record, in: context) { photo.recordID = survivor.id.uuidString }
            context.delete(record)
            if takesClient {
                for photo in photos(of: survivor, in: context) where photo.clientID != survivor.clientID { photo.clientID = survivor.clientID }
                // A visit the copy's device didn't have when the client was chosen.
                if !isBilled, survivor.visitID.isEmpty, survivor.visitLeftDue == nil { takeVisit(for: [survivor], in: context) }
            }
            merged += 1
        }
        if merged > 0 { try? context.save() }
        return merged
    }

    /// `records` as jobs, each with every copy there is of it: the one rule
    /// for what counts as one job, asked by billing, the merge, and the Service
    /// Report. Copies share a source key, or are of one helper's report: of two
    /// devices that took it in, one may have had the day's visit and the other
    /// not, so their keys differ. Records that can't be one job
    /// (`isSameWork`) are never put together, whatever they share. In order
    /// of age, so every device comes to the same answer.
    static func jobs(_ records: [ServiceRecord]) -> [[ServiceRecord]] {
        // No helper's work: the key alone says it.
        guard records.contains(where: { !$0.crewReportID.isEmpty }) else {
            return Array(Dictionary(grouping: records) { $0.sourceKey.isEmpty ? $0.id.uuidString : $0.sourceKey }.values)
        }
        func links(_ record: ServiceRecord) -> [String] {
            // The report first: it says for certain which job this is.
            [record.crewReportID.isEmpty ? "" : "report:" + record.crewReportID, record.sourceKey].filter { !$0.isEmpty }
        }
        var jobs: [[ServiceRecord]] = []
        var linked: [String: Set<Int>] = [:]
        for record in records.sorted(by: { isOlder($0, than: $1) }) {
            var job = [record]
            for index in links(record).flatMap({ (linked[$0] ?? []).sorted() }) {
                let other = jobs[index]
                guard other.allSatisfy({ one in job.allSatisfy { isSameWork(one, $0) } }) else { continue }
                job = other + job
                jobs[index] = []
            }
            for link in Set(job.flatMap(links)) {
                linked[link] = (linked[link] ?? []).filter { !jobs[$0].isEmpty }.union([jobs.count])
            }
            jobs.append(job)
        }
        return jobs.filter { !$0.isEmpty }
    }

    /// Whether two records under one key can be copies of one job. Jobs from
    /// two reports never are, nor is a helper's job and one another run did.
    /// A helper's job and a visit ticked off with no run are: the helper did
    /// that visit.
    private static func isSameWork(_ a: ServiceRecord, _ b: ServiceRecord) -> Bool {
        if a.crewReportID == b.crewReportID { return true }
        if !a.crewReportID.isEmpty && !b.crewReportID.isEmpty { return false }
        return a.runID.isEmpty || b.runID.isEmpty || a.runID == b.runID
    }

    // MARK: - A scheduled visit

    /// Marks `visit` complete, adds the next visit of its series if it needs
    /// one, and records the work. The record is dated when the visit was due,
    /// or now if that's still ahead: a visit ticked off the next morning was
    /// done the day before. No record for a visit without a client on file.
    ///
    /// `job`: a route's job for this visit's work (`routeJob(for:)`, for
    /// Past Due's Done) becomes the visit's record instead of a second one,
    /// as if the route had taken the visit: put under the visit's key, its
    /// route, times and services kept, the visit completed when the job was.
    @discardableResult
    static func complete(_ visit: ScheduledVisit, among visits: [ScheduledVisit], in context: ModelContext,
                         now: Date = .now, linking job: ServiceRecord? = nil) -> ServiceRecord? {
        let job = job.flatMap { $0.visitID.isEmpty && $0.clientID == visit.clientID ? $0 : nil }
        markCompleted(visit, at: job?.performedAt ?? now, among: visits, in: context)

        guard let client = Self.client(visit.clientID, in: context) else { return nil }
        if let job {
            job.sourceKey = visitKey(visit.id)
            job.visitID = visit.id.uuidString
            job.setVisitLeftDue(nil)
            visit.serviceLogged = true
            billFromVisit(job, visit, in: context)
            return job
        }
        let record = record(forKey: visitKey(visit.id), source: .visit,
                            operatorID: visit.operatorID, client: client, in: context).record
        fill(record, from: visit, client: client, performedAt: min(visit.scheduledDate, now), in: context)
        return record
    }

    /// Completed, and its series continued if it needs a next visit. A series
    /// is created up front, so its next visit usually exists already; only a
    /// series with nothing still scheduled after this visit gets one more.
    private static func markCompleted(_ visit: ScheduledVisit, at date: Date,
                                      among visits: [ScheduledVisit]? = nil, in context: ModelContext) {
        visit.status = .completed
        visit.completedAt = date
        ClientVisits.addNext(after: visit, among: visits ?? series(of: visit, in: context), in: context)
    }

    /// The visits of `visit`'s repeating series, its own included.
    static func series(of visit: ScheduledVisit, in context: ModelContext) -> [ScheduledVisit] {
        let seriesID = visit.seriesID
        return (try? context.fetch(FetchDescriptor<ScheduledVisit>(
            predicate: #Predicate { $0.seriesID == seriesID }))) ?? []
    }

    // MARK: - Services

    /// The services with these IDs, in the catalog's order, priced for the
    /// client's property the way Record Services prices them. A service since
    /// deleted from the catalog is left out: there's nothing to name it by.
    static func lines(for serviceIDs: [String], client: Client, propertyID: String = "", multiplier: Double = 1,
                      catalog: [ServiceItem]? = nil, in context: ModelContext) -> [ServiceRecord.Line] {
        let wanted = Set(serviceIDs)
        guard !wanted.isEmpty,
              let catalog = catalog ?? (try? context.fetch(FetchDescriptor<ServiceItem>())) else { return [] }
        // Priced for the place the work was at (Place): its measured zones.
        // A missing place has none: never the main house's.
        let zones = Place.zones(of: client, propertyID: propertyID)
        return catalog
            .filter { wanted.contains($0.id.uuidString) }
            .sorted { catalogOrder($0, $1) }
            .map { service in
                ServiceRecord.Line(
                    serviceID: service.id.uuidString, name: service.name, unitType: service.unitType,
                    price: InvoiceLines.propertyPrice(unitType: service.unitType, pricePerUnit: service.pricePerUnit,
                                                      zones: zones, multiplier: multiplier))
            }
    }
}

extension StopRecording {
    /// Record Services as it opens for `visit` with no record saved: its
    /// expected services ticked at the visit's prices (after hours
    /// included), priced by `ServiceLog.lines(for:)` as plain Complete
    /// prices them, so saving it as it opened records what Complete would.
    /// The one place that's worked out: the sheet and its tests both use it.
    @MainActor
    static func opening(visit: ScheduledVisit, client: Client, services: [Service], zones: [InvoiceLines.Zone],
                        in context: ModelContext) -> StopRecording {
        let lines = ServiceLog.lines(for: visit.expectedServiceIDs, client: client, propertyID: visit.propertyID,
                                     multiplier: visit.priceMultiplier, in: context)
        return loading(lines, services: services, zones: zones)
    }
}
