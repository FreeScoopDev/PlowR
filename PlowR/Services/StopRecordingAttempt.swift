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
/// Taken back: the photos and the invoice this attempt made, the record if
/// this attempt made it, otherwise every stored field of the record as it
/// was; the stop's notes and services; the day's visit's `serviceLogged`
/// and `proposalID`. Not taken back: what marking the invoice sent did to
/// the client's follow-up (`DocumentSent.awaitResponse`).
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
    }

    /// After a failed save: puts things back as they were before the attempt.
    func undo(in context: ModelContext) {
        photos.forEach { context.delete($0) }
        if let invoice { context.delete(invoice) }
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
    }
}
