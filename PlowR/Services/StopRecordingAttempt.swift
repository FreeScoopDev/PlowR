import Foundation
import SwiftData

/// One Save of Record Services at a route stop, and what a failed save takes
/// back. The save writes the stop's record (made if there was none), the
/// stop's notes and services, photos and maybe a draft invoice, all pending
/// in the shared context until it saves. A failed save used to take back
/// only the photos: the rest stayed pending, so trying again wrote over
/// stale lines (an invoiced record locks its services), and after Skip the
/// next save anywhere stored work the user had walked away from.
///
/// Taken back: the photos and the invoice this attempt made (its line
/// items go with it), the record if this attempt made it, otherwise every stored field
/// of the record as it was; the stop's notes and services; the day's
/// visit's `serviceLogged` and `proposalID`; and what marking the invoice
/// sent did to the client's follow-up (`DocumentSent.awaitResponse`:
/// `lastMessageSentAt` and `clientRespondedAt`).
@MainActor
struct StopRecordingAttempt {
    private let stop: RouteStop
    /// The record the save writes to, if it was there before (nil: it makes one).
    private let existing: ServiceRecord?
    private let recordBefore: ServiceRecord.Fields?
    private let stopNotes: String
    private let stopServiceIDs: [String]
    private let visit: ScheduledVisit?
    private let visitServiceLogged: Bool
    private let visitProposalID: String
    private let followUp: ClientFollowUp

    /// The record the save wrote, once it has.
    var record: ServiceRecord?
    /// The invoice this attempt made, if any.
    var invoice: Proposal?
    var photos: [StopPhoto] = []

    /// Taken just before saving, as `ServiceLog.saveRecording` will look the record up.
    init(_ stop: RouteStop, of client: Client, run: UUID, startedAt: Date, runStartedAt: Date? = nil,
         in context: ModelContext) {
        self.stop = stop
        let target = ServiceLog.targetForStop(stop, of: client, run: run, startedAt: startedAt,
                                              runStartedAt: runStartedAt, in: context)
        existing = target.record
        recordBefore = target.record.map { ServiceRecord.Fields(of: $0) }
        stopNotes = stop.completedNotes
        stopServiceIDs = stop.completedServiceIDs
        visit = target.visit
        visitServiceLogged = target.visit?.serviceLogged ?? false
        visitProposalID = target.visit?.proposalID ?? ""
        followUp = ClientFollowUp(client)
    }

    /// After a failed save: puts things back as they were before the attempt.
    func undo(in context: ModelContext) {
        photos.forEach { context.delete($0) }
        if let invoice { context.delete(invoice) }   // its line items go with it (cascade)
        if let existing, let recordBefore {
            if !existing.isDeleted { recordBefore.restore(to: existing) }
        } else if let record {
            context.delete(record)   // made by this attempt
        }
        if stop.completedNotes != stopNotes { stop.completedNotes = stopNotes }
        if stop.completedServiceIDs != stopServiceIDs { stop.completedServiceIDs = stopServiceIDs }
        if let visit {
            if visit.serviceLogged != visitServiceLogged { visit.serviceLogged = visitServiceLogged }
            if visit.proposalID != visitProposalID { visit.proposalID = visitProposalID }
        }
        followUp.restore()
    }
}

/// One Save of Record Services for a scheduled visit (visit mode), and what
/// a failed save takes back: everything `ServiceLog.saveVisitRecording`
/// and the sheet's invoice did. The visit's completion (status, completion
/// time, `serviceLogged`, through `UndoVisitState`, the Schedule's Undo's
/// own) and its `proposalID`; the series' next visit `ClientVisits.addNext`
/// added; the record (deleted if this made it, else its fields put back);
/// the invoice and its line items; the photos; and the client's follow-up
/// fields a Mark Sent wrote. Try Again then starts from where the sheet
/// opened, so it saves the lines on screen now.
@MainActor
struct VisitRecordingAttempt {
    private let visit: ScheduledVisit
    private let visitBefore: UndoVisitState
    private let visitProposalID: String
    private let seriesBefore: Set<UUID>
    private let existing: ServiceRecord?
    private let recordBefore: ServiceRecord.Fields?
    private let followUp: ClientFollowUp

    var record: ServiceRecord?
    var invoice: Proposal?
    var photos: [StopPhoto] = []

    /// Taken just before saving.
    init(_ visit: ScheduledVisit, of client: Client, in context: ModelContext) {
        self.visit = visit
        visitBefore = UndoVisitState(of: visit)
        visitProposalID = visit.proposalID
        seriesBefore = Set(ServiceLog.series(of: visit, in: context).map(\.id))
        existing = ServiceLog.record(forKey: ServiceLog.visitKey(visit.id), in: context)
        recordBefore = existing.map { ServiceRecord.Fields(of: $0) }
        followUp = ClientFollowUp(client)
    }

    /// After a failed save: puts things back as they were before the attempt.
    func undo(in context: ModelContext) {
        photos.forEach { context.delete($0) }
        if let invoice { context.delete(invoice) }   // its line items go with it (cascade)
        if let existing, let recordBefore {
            if !existing.isDeleted { recordBefore.restore(to: existing) }
        } else if let record, !record.isDeleted {
            context.delete(record)   // made by this attempt
        }
        // Only what this attempt added: the series as it was before is kept.
        if !visit.seriesID.isEmpty {
            for added in ServiceLog.series(of: visit, in: context) where !seriesBefore.contains(added.id) {
                context.delete(added)
            }
        }
        visitBefore.restore()
        if visit.proposalID != visitProposalID { visit.proposalID = visitProposalID }
        followUp.restore()
    }
}

/// A client's "Awaiting Response" fields before a save that may mark an
/// invoice sent (`DocumentSent.markSent` → `awaitResponse`), put back after
/// a failed one. Shared by both attempts.
@MainActor
struct ClientFollowUp {
    private let client: Client
    private let lastMessageSentAt: Date?
    private let clientRespondedAt: Date?

    init(_ client: Client) {
        self.client = client
        lastMessageSentAt = client.lastMessageSentAt
        clientRespondedAt = client.clientRespondedAt
    }

    func restore() {
        guard !client.isDeleted else { return }
        if client.lastMessageSentAt != lastMessageSentAt { client.lastMessageSentAt = lastMessageSentAt }
        if client.clientRespondedAt != clientRespondedAt { client.clientRespondedAt = clientRespondedAt }
    }
}
