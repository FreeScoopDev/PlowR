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
        // Siri or Control Center, with Record Job open here: it is saved as
        // its own Save would, so the report has what it says.
        if let job = outbox.openJob, job.id == stop.id, job.run == work.runID, job.isChanged {
            do {
                try CrewJobSaving.keep(job, isDone: outbox.isDone(job), at: work.finishedAt, outbox: outbox)
            } catch {
                Self.log.error("An open job couldn't be stored")
                return .refused
            }
        }
        var recorded = RecordedStop(awaitsDeparture: true)
        // The business has this stop's job, and it stays as it is. The route
        // goes on, and what was entered here is said to be too late.
        if let runID = work.runID, outbox.isWithBusiness(stop.id, run: runID) {
            guard let first = letGo(of: stop, run: runID) else { return .refused }
            stop.actualMinutes = first.minutes
            // Leaving now isn't when they left the visit it tells of.
            recorded.awaitsDeparture = false
            return .recorded(recorded)
        }
        // What the button named, by the button's own rule.
        let visit = CrewVisitWork(at: stop, run: work.runID, startedAt: work.startedAt, outbox: outbox)
        let entered = visit.draft
        visit.putBack(on: stop)
        if visit.takesExpectedServices {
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
        report.quantities = stop.completedServiceIDs.map { entered?.quantities[$0] ?? "" }
        report.customItemNames = entered?.customItemNames ?? []
        let catalog = (try? context?.fetch(FetchDescriptor<ServiceItem>())) ?? []
        report.serviceNames = (earlier?.report ?? report).names(of: stop.completedServiceIDs, catalog: catalog.namesByID)
        let heldUntil = work.finishedAt.addingTimeInterval(ActiveRouteStore.undoWindow)
        // The photos go first: a report on disk never lacks one entered for it.
        let photos: [String]
        switch hand(entered?.photos ?? [], to: report, at: stop, by: writer, heldUntil: heldUntil) {
        case .added(let names): photos = names
        // Only a pass's are too late: a job the business has was let go of.
        case .tooLate, .refused: return .refused
        }
        // Once a report has it, what was entered isn't used again.
        let draft = CrewDraftUse(outbox: outbox, name: report.recordName, isTaken: entered != nil,
                                 used: .init(services: stop.completedServiceIDs, notes: stop.completedNotes), photos: photos)
        if let earlier, earlier.isBy(writer),
           earlier.isMovedPast(startedAt: work.startedAt), let first = earlier.report, first.outcome == .done {
            // With nothing entered on this visit, what is on the stop was left
            // there by an earlier one: reported then, and maybe changed since.
            report = entered == nil ? first : first.replacingWork(with: report)
            stop.actualMinutes = first.minutes
            // Leaving now isn't when they left the visit it tells of.
            recorded.awaitsDeparture = false
            if report == first {
                draft.take()
                recorded.completion = draft.isTaken ? draft : nil
                outbox.releaseHeld(except: photos)
                return .recorded(recorded)
            }
        }
        // The business was told this stop was passed, and now it's done: the
        // done report takes that one's place, and is sent.
        let passed = outbox.entry(named: report.recordName)
        if passed?.isWithBusiness == true, passed?.isBy(writer) == true, passed?.report?.outcome != .done {
            Self.log.notice("A stop the business had as passed was done after all: its report is sent again")
        }
        var before: CrewOutboxEntry?
        do {
            before = try outbox.save(report, by: writer, heldUntil: heldUntil)
        } catch {
            Self.log.error("A helper's job couldn't be stored")
            outbox.withdraw(photos: photos)
            return .refused
        }
        draft.take()
        // Left by PlowR being ended before the route moved on: this same
        // completion, so Undo takes it back too, unless iCloud has it.
        if let left = before, !left.isMovedPast(startedAt: work.startedAt), left.systemFields == nil { before = nil }
        // The route moves on now, so the job before can't be undone.
        outbox.releaseHeld(except: [report.recordName] + photos)
        recorded.completion = CrewCompletion(outbox: outbox, draft: draft, before: before, after: report,
                                             photosAfter: outbox.photos(of: report.recordName))
        return .recorded(recorded)
    }

    /// Leaves `stop`, whose done job the business has, with nothing recorded:
    /// what was entered there is noted as too late. That job; nil: it couldn't
    /// be noted, so the route stays here.
    private func letGo(of stop: RouteStop, run: UUID) -> CrewStopReport? {
        let name = CrewStopReport.recordName(runID: run.uuidString, stopID: stop.id.uuidString)
        guard let report = outbox.entry(named: name)?.report else { return nil }
        do { try outbox.noteTooLate(name) } catch {
            Self.log.error("What was entered at a stop the business has couldn't be noted")
            return nil
        }
        outbox.releaseHeld()
        return report
    }

    func pass(_ work: PassedStop, in context: ModelContext?) -> Bool {
        guard let writer = writer(), let runID = work.runID else { return false }
        if outbox.isWithBusiness(work.stop.id, run: runID) {
            guard letGo(of: work.stop, run: runID) != nil else { return false }
            if case .cantService = work.why { outbox.noteReasonLost(at: work.stop.id, clientName: work.stop.clientName, run: runID) }
            return true
        }
        let visit = CrewVisitWork(at: work.stop, run: runID, startedAt: work.startedAt, outbox: outbox)
        let entered = visit.draft
        visit.putBack(on: work.stop)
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
           earlier.isMovedPast(startedAt: work.startedAt) {
            outbox.releaseHeld()
            return true
        }
        // A note entered here is in the report, and photos go with it. Work
        // never does.
        let isPassedOn = entered?.isWork == false
        var photos: [String] = []
        switch hand(isPassedOn ? entered?.photos ?? [] : [], to: report, at: work.stop, by: writer) {
        case .added(let names): photos = names
        case .tooLate: break
        case .refused: return false
        }
        do {
            try outbox.save(report, by: writer)
        } catch CrewOutboxRefusal.received {
            // The business has this stop's report: the route goes on.
        } catch {
            Self.log.error("A helper's job couldn't be stored")
            outbox.withdraw(photos: photos)
            return false
        }
        if isPassedOn { outbox.markDraft(report.recordName, used: .init(notes: work.stop.completedNotes)) }
        outbox.releaseHeld()
        return true
    }

    private enum Handed {
        case added([String])
        /// The business has the stop's report: noted as missed.
        case tooLate
        /// There is no room to write them: the stop isn't done.
        case refused
    }

    /// Puts the photos entered at `stop` in the outbox for `report`, about to
    /// be written. When the business has that stop's report they can't go
    /// with it any more: that is written down, so every message names them.
    private func hand(_ photos: [CrewJobPhoto], to report: CrewStopReport, at stop: RouteStop, by writer: CrewWriter,
                      heldUntil: Date? = nil) -> Handed {
        do {
            return .added(try outbox.add(photos, to: report.recordName, isDone: report.outcome == .done, by: writer,
                                         heldUntil: heldUntil))
        } catch CrewOutboxRefusal.received {
            do {
                try outbox.noteMissed(report.recordName, stopID: stop.id.uuidString, clientName: stop.clientName,
                                      at: report.finishedAt ?? report.startedAt ?? .distantPast, photos: photos.count,
                                      wasDone: outbox.entry(named: report.recordName)?.report?.outcome == .done)
                return .tooLate
            } catch {}
        } catch {}
        Self.log.error("A helper's photos couldn't be stored")
        return .refused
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

    /// An edit to the stop's report, sent again if it had been, and the one
    /// change a job the business has still takes (`CrewOutbox.edit`). False: the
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
        // Any still here are of a run that nothing ended.
        outbox.forgetLeftDrafts()
        save(run)
    }

    func runMoved(_ run: RunPosition) {
        save(run)
        // The last stop can't be undone.
        if run.progress.currentStopID == nil { outbox.releaseHeld() }
    }

    func runEnded(_ run: RunPosition) {
        save(run, endedAt: run.at)
        outbox.forgetDrafts(endingRun: run.runID)
        outbox.releaseHeld()
        outbox.tidy()
    }

    func savedRunDropped(_ run: UUID, at time: Date) {
        // As whoever ran it: that may not be who is signed in now.
        let entry = outbox.entry(named: CrewRecordType.run.name(run.uuidString))
        let isAnothers = entry.map { its in writer().map { !its.isBy($0) } ?? true } ?? false
        outbox.forgetDrafts(endingRun: run, as: isAnothers ? .otherAccount : .unshared)
        guard let entry, var kept = entry.run, kept.endedAt == nil else { return }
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
        both.serviceNames = later.serviceNames
        both.customItemNames = later.customItemNames
        both.notes = later.notes
        return both
    }
}

/// What was entered in Record Job, as the report that took it. By itself, a
/// completion that left the report as it was.
private struct CrewDraftUse: RecordedCompletion {
    let outbox: CrewOutbox
    let name: String
    /// Something was entered on this visit.
    let isTaken: Bool
    let used: CrewJobDraft.Used
    /// The photos that came with it, by record name.
    let photos: [String]

    func take() {
        if isTaken { outbox.markDraft(name, used: used) }
    }

    /// What was entered counts as not done again. False: that couldn't be
    /// written down.
    func giveBack() -> Bool {
        guard isTaken else { return true }
        return outbox.markDraft(name, used: nil)
    }

    /// After an undo: the business may have got the job meanwhile, and then
    /// what was given back can't go any more. With no room to note that now,
    /// it is noted as the route leaves the stop.
    func noteIfTooLate() {
        guard outbox.isDoneWithBusiness(name) else { return }
        do { try outbox.noteTooLate(name) } catch {
            Logger(subsystem: "Scoops.PlowR", category: "Crew").error("What an undo gave back too late couldn't be noted")
        }
    }

    var fieldsChanged: Bool { false }
    func isChanged(in context: ModelContext?) -> Bool { false }
    /// On a full disk the photos stay with the job, which then still has all
    /// that was entered.
    func undo(in context: ModelContext?) {
        guard giveBack() else { return }
        outbox.withdraw(photos: photos)
        noteIfTooLate()
    }
}

/// A completion a helper can still take back: its report, as completing left it.
private struct CrewCompletion: RecordedCompletion {
    let outbox: CrewOutbox
    let draft: CrewDraftUse
    let before: CrewOutboxEntry?
    let after: CrewStopReport
    let photosAfter: Set<String>

    /// Its departure aside, which Undo takes back with the rest, and its
    /// number, which the outbox gave it.
    var fieldsChanged: Bool {
        guard var now = outbox.entry(named: after.recordName)?.report,
              let kept = try? CrewStopReport(record: after.record) else { return true }
        now.leftAt = kept.leftAt
        now.revision = kept.revision
        return now != kept
    }

    func isChanged(in context: ModelContext?) -> Bool {
        fieldsChanged || !outbox.photos(of: after.recordName).isSubset(of: photosAfter)
    }

    /// With an earlier report to put back, all of it or nothing: that report
    /// beside a job still marked as in it would lose what was entered with
    /// nothing said. With none, a job marked so and in no report is still
    /// known as not done (`CrewJobDraft.isEntered`).
    func undo(in context: ModelContext?) {
        let log = Logger(subsystem: "Scoops.PlowR", category: "Crew")
        guard draft.giveBack() || before == nil else {
            return log.error("A helper's undone job couldn't be written, so its report stays")
        }
        do {
            try outbox.withdraw(report: after.recordName, restoring: before)
            outbox.withdraw(photos: draft.photos)
            draft.noteIfTooLate()
        } catch {
            draft.take()
            log.error("A helper's undone job couldn't be taken back")
        }
    }
}
