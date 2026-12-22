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
        report.minutes = stop.actualMinutes
        report.completedServiceIDs = stop.completedServiceIDs
        let earlier = outbox.entry(named: report.recordName)
        // What Record Job was told here, unless that was for an earlier visit.
        var entered = outbox.draft(for: report.recordName)
        if let draft = entered, let finished = earlier?.report?.finishedAt, draft.savedAt <= finished,
           earlier.map({ movedPast($0, startedAt: work.startedAt) }) == true { entered = nil }
        report.quantities = stop.completedServiceIDs.map { entered?.quantities[$0] ?? "" }
        report.customItemNames = entered?.customItemNames ?? []
        if let earlier, earlier.isBy(writer),
           movedPast(earlier, startedAt: work.startedAt), let first = earlier.report, first.outcome == .done {
            report = entered == nil ? first.adding(report) : first.replacingWork(with: report)
            stop.actualMinutes = first.minutes
            // Leaving now isn't when they left the visit it tells of.
            recorded.awaitsDeparture = false
            if report == first {
                outbox.releaseHeld()
                return .recorded(recorded)
            }
        }
        // The business was told this stop was passed, and now it's done: the
        // done report takes that one's place, and is sent.
        let passed = outbox.entry(named: report.recordName)
        if passed?.receivedAt != nil, passed?.isBy(writer) == true, passed?.report?.outcome != .done {
            Self.log.notice("A stop the business had as passed was done after all: its report is sent again")
        }
        var before: CrewOutboxEntry?
        do {
            before = try outbox.save(report, by: writer,
                                     heldUntil: work.finishedAt.addingTimeInterval(ActiveRouteStore.undoWindow))
        } catch CrewOutboxRefusal.received {
            // The business has this stop's done report, and it stays as it is.
            Self.log.notice("A stop the business already had as done was completed again: nothing was written")
            outbox.releaseHeld()
            recorded.awaitsDeparture = false
            return .recorded(recorded)
        } catch {
            Self.log.error("A helper's job couldn't be stored")
            return .refused
        }
        // Left by PlowR being ended before the route moved on: this same
        // completion, so Undo takes it back too, unless iCloud has it.
        if let left = before, !movedPast(left, startedAt: work.startedAt), left.systemFields == nil { before = nil }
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
        // Done earlier on this run (the owner moved a stop, and the route came
        // back to it): the work there stands. Not a report left by PlowR being
        // ended before the route moved on: the stop was never shown as done.
        if let earlier = outbox.entry(named: report.recordName), earlier.isBy(writer), earlier.report?.outcome == .done,
           movedPast(earlier, startedAt: work.startedAt) {
            outbox.releaseHeld()
            return true
        }
        do {
            try outbox.save(report, by: writer)
        } catch CrewOutboxRefusal.received {
            // The business has this stop's report: the route goes on.
        } catch {
            Self.log.error("A helper's job couldn't be stored")
            return false
        }
        outbox.releaseHeld()
        return true
    }

    /// Whether the route had moved on from the stop after `entry` was written,
    /// and has come back to it since. Its timer starts again then; it goes on
    /// from the same start when PlowR was ended between writing the report
    /// and saving that the route moved on.
    private func movedPast(_ entry: CrewOutboxEntry, startedAt: Date?) -> Bool {
        entry.report?.startedAt != startedAt.map { CrewValue.wholeMilliseconds($0) }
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

    func runStarted(_ run: RunPosition) {
        outbox.forgetDrafts()
        save(run)
    }

    func runMoved(_ run: RunPosition) {
        save(run)
        // The last stop can't be undone.
        if run.progress.currentStopID == nil { outbox.releaseHeld() }
    }

    func runEnded(_ run: RunPosition) {
        save(run, endedAt: run.at)
        outbox.forgetDrafts()
        outbox.releaseHeld()
        outbox.tidy()
    }

    func savedRunDropped(_ run: UUID, at time: Date) {
        // As whoever ran it: that may not be who is signed in now.
        guard let entry = outbox.entry(named: CrewRecordType.run.name(run.uuidString)), var kept = entry.run,
              kept.endedAt == nil else { return }
        if writer().map(entry.isBy) == true || kept.updatedAt == .distantPast {
            kept.endedAt = time
            kept.updatedAt = time
        } else {
            // Another person's, found later: it ended when it was last known.
            kept.endedAt = kept.updatedAt
        }
        outbox.keep(kept, by: entry.writer)
    }

    /// Written whole each time. One that can't be written now is owed, the
    /// last one above all (`CrewOutbox.keep`).
    private func save(_ run: RunPosition, endedAt: Date? = nil) {
        guard let writer = writer() else { return }
        let progress = run.progress
        let earlier = outbox.entry(named: CrewRecordType.run.name(run.runID.uuidString))?.run
        let position = CrewRun(
            runID: run.runID.uuidString, routeID: progress.routeID.uuidString,
            // As it was when the run started, whatever it is called since.
            routeName: earlier?.routeName ?? progress.routeName, memberID: writer.memberID, memberName: writer.memberName,
            startedAt: run.startedAt, endedAt: endedAt, currentStopID: progress.currentStopID?.uuidString ?? "",
            completedCount: progress.completedStops, totalStops: progress.totalStops, updatedAt: run.at)
        outbox.keep(position, by: writer)
    }
}

private extension CrewStopReport {
    /// This visit's times, with the work as Record Job left it at a later
    /// one: it opened with everything here, so what is gone was taken off.
    func replacingWork(with later: CrewStopReport) -> CrewStopReport {
        var both = self
        both.completedServiceIDs = later.completedServiceIDs
        both.quantities = later.quantities
        both.customItemNames = later.customItemNames
        both.notes = later.notes
        return both
    }

    /// This visit, with the work of a later one at the same stop on the same
    /// run added. Its times, and what was entered for its services, stay.
    func adding(_ later: CrewStopReport) -> CrewStopReport {
        var both = self
        for id in later.completedServiceIDs where !both.completedServiceIDs.contains(id) {
            both.completedServiceIDs.append(id)
            both.quantities.append("")
        }
        if later.notes.hasPrefix(notes) {
            both.notes = later.notes
        } else if !later.notes.isEmpty, !notes.components(separatedBy: .newlines).contains(later.notes) {
            both.notes += "\n" + later.notes
        }
        return both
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
