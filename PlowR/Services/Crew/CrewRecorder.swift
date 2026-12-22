import Foundation
import OSLog
import SwiftData

/// What a helper's run of a shared route writes: a report for each stop and
/// the run itself, in the outbox on this phone (`CrewOutbox`). It reads no
/// model but the helper's own three, opens no other database, and has no
/// price in it. With no writer (who this is isn't known yet) or no room to
/// write, it refuses the stop: one never shows as done with no report.
struct CrewRecorder: RouteRecorder {
    let outbox: CrewOutbox
    let appVersion: String
    /// Who records, for which crew, now.
    let writer: () -> CrewWriter?

    private static let log = Logger(subsystem: "Scoops.PlowR", category: "Crew")

    // MARK: Stops

    func complete(_ work: CompletedStop, in context: ModelContext?) -> RecordOutcome {
        let stop = work.stop
        var recorded = RecordedStop(awaitsDeparture: true)
        // The services the button named, unless some are on the stop already.
        if stop.completedServiceIDs.isEmpty {
            let named = onTheCatalog(work.services, in: context)
            stop.completedServiceIDs = named
            recorded.servicesAdded = named
        }
        guard let writer = writer(), let runID = work.runID else { return .refused }
        var report = report(for: stop, run: runID, by: writer, outcome: .done, startedAt: work.startedAt,
                            finishedAt: work.finishedAt, site: work.site)
        // As the stop's own time is counted (`ActiveRouteStore`).
        report.minutes = max(1, Int(work.minutes.rounded()))
        report.completedServiceIDs = stop.completedServiceIDs
        report.quantities = stop.completedServiceIDs.map { _ in "" }
        let before: CrewOutboxEntry?
        do {
            before = try outbox.save(report, by: writer,
                                     heldUntil: work.finishedAt.addingTimeInterval(ActiveRouteStore.undoWindow))
        } catch {
            Self.log.error("A helper's job couldn't be stored")
            return .refused
        }
        // The route moves on now, so the job before can't be undone.
        outbox.releaseHeld(except: report.recordName)
        recorded.completion = CrewCompletion(outbox: outbox, before: before, after: report,
                                             photosAfter: outbox.photos(of: report.recordName))
        return .recorded(recorded)
    }

    func pass(_ work: PassedStop, in context: ModelContext?) -> Bool {
        guard let writer = writer(), let runID = work.runID else { return false }
        var report = report(for: work.stop, run: runID, by: writer, outcome: .belowTrigger, startedAt: work.startedAt,
                            finishedAt: work.passedAt, site: work.site)
        if case .cantService(let reason) = work.why {
            report.outcome = .cantService
            report.cantServiceReason = reason
        }
        do {
            try outbox.save(report, by: writer)
        } catch {
            Self.log.error("A helper's job couldn't be stored")
            return false
        }
        outbox.releaseHeld()
        return true
    }

    private func report(for stop: RouteStop, run: UUID, by writer: CrewWriter, outcome: CrewStopReport.Outcome,
                        startedAt: Date?, finishedAt: Date, site: SiteTimes) -> CrewStopReport {
        CrewStopReport(runID: run.uuidString, stopID: stop.id.uuidString, routeID: stop.route?.id.uuidString ?? "",
                       // A custom stop has no client: the row's ID is this phone's own.
                       clientID: stop.isCustomStop ? "" : stop.clientID.uuidString,
                       propertyID: stop.isCustomStop ? "" : stop.propertyID,
                       clientName: stop.clientName, address: stop.clientAddress, outcome: outcome,
                       startedAt: startedAt, finishedAt: finishedAt, arrivedAt: site.arrivedAt, leftAt: site.leftAt,
                       notes: stop.completedNotes, memberID: writer.memberID, memberName: writer.memberName,
                       appVersion: appVersion)
    }

    /// `services` less any gone from the business's catalog since the button
    /// was drawn. All of them when the catalog can't be read.
    private func onTheCatalog(_ services: [String], in context: ModelContext?) -> [String] {
        guard !services.isEmpty, let items = try? context?.fetch(FetchDescriptor<ServiceItem>()) else { return services }
        let known = Set(items.map(\.id.uuidString))
        return services.filter(known.contains)
    }

    /// An edit to the stop's report, sent again if it had been. False: the
    /// route's database has nothing to save for it.
    func departed(run: UUID, stop: UUID, at time: Date, in context: ModelContext?) -> Bool {
        guard let writer = writer() else { return false }
        let name = CrewStopReport.recordName(runID: run.uuidString, stopID: stop.uuidString)
        do {
            try outbox.edit(report: name, by: writer) { $0.leftAt = time }
        } catch {
            Self.log.error("A departure couldn't be stored")
        }
        return false
    }

    // Below Trigger is a report here, not a check of its own.
    func contradictedCheck(at stop: UUID, run: UUID?, in context: ModelContext) -> (any ContradictedCheck)? { nil }
    func deleteCheck(_ id: UUID, in context: ModelContext) -> Bool { false }

    func hasRecorded(run: UUID, in context: ModelContext) -> Bool? {
        outbox.entries().contains { $0.report?.runID == run.uuidString }
    }

    // MARK: The run

    func runStarted(_ run: RunPosition) { save(run) }

    func runMoved(_ run: RunPosition) {
        save(run)
        // The last stop can't be undone.
        if run.progress.currentStopID == nil { outbox.releaseHeld() }
    }

    func runEnded(_ run: RunPosition) {
        save(run, endedAt: run.at)
        outbox.releaseHeld()
        outbox.tidy()
    }

    func savedRunDropped(_ run: UUID, at time: Date) {
        guard let writer = writer(), var kept = outbox.entry(named: CrewRecordType.run.name(run.uuidString))?.run,
              kept.endedAt == nil else { return }
        kept.endedAt = time
        kept.updatedAt = time
        save(kept, by: writer)
    }

    /// Written whole each time, so one that failed is made good by the next.
    private func save(_ run: RunPosition, endedAt: Date? = nil) {
        guard let writer = writer() else { return }
        let progress = run.progress
        let earlier = outbox.entry(named: CrewRecordType.run.name(run.runID.uuidString))?.run
        save(CrewRun(runID: run.runID.uuidString, routeID: progress.routeID.uuidString,
                     // As it was when the run started, whatever it is called since.
                     routeName: earlier?.routeName ?? progress.routeName, memberID: writer.memberID,
                     memberName: writer.memberName, startedAt: run.startedAt, endedAt: endedAt,
                     currentStopID: progress.currentStopID?.uuidString ?? "", completedCount: progress.completedStops,
                     totalStops: progress.totalStops, updatedAt: run.at), by: writer)
    }

    private func save(_ run: CrewRun, by writer: CrewWriter) {
        do { try outbox.save(run, by: writer) } catch { Self.log.error("A helper's run couldn't be stored") }
    }
}

/// A completion a helper can still take back: its report, as completing left it.
private struct CrewCompletion: RecordedCompletion {
    let outbox: CrewOutbox
    let before: CrewOutboxEntry?
    let after: CrewStopReport
    let photosAfter: Set<String>

    /// Its departure aside, which Undo takes back with the rest.
    var fieldsChanged: Bool {
        guard var now = outbox.entry(named: after.recordName)?.report,
              let kept = try? CrewStopReport(record: after.record) else { return true }
        now.leftAt = kept.leftAt
        return now != kept
    }

    func isChanged(in context: ModelContext?) -> Bool {
        fieldsChanged || !outbox.photos(of: after.recordName).isSubset(of: photosAfter)
    }

    func undo(in context: ModelContext?) {
        do {
            try outbox.withdraw(report: after.recordName, restoring: before)
        } catch {
            Logger(subsystem: "Scoops.PlowR", category: "Crew").error("A helper's undone job couldn't be taken back")
        }
    }
}
