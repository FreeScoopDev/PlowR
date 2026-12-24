import Foundation
import SwiftData

/// Record Services' stop-mode Save, as one function: the stop's record
/// (`ServiceLog.saveRecording`), its photos (`StopPhoto.make`), the invoice
/// asked for, then the save itself, with everything taken back if it fails
/// (`StopRecordingAttempt`, `SaveOrAlert`). The sheet's Save and the route
/// card's Camera both save through here, so a photo from the card is
/// stored exactly as one saved through Record Services is.
@MainActor
enum StopRecordingSave {
    /// What Save does about an invoice: Record Services' Invoice row.
    enum Invoice: CaseIterable {
        case none, draft, sent

        /// The Invoice row's choice.
        var choiceLabel: String {
            switch self {
            case .none: "None"
            case .draft: "Draft"
            case .sent: "Mark Sent"
            }
        }

        /// The bottom button's words.
        var saveTitle: String {
            switch self {
            case .none: "Save"
            case .draft: "Save & Draft Invoice"
            case .sent: "Save & Mark Sent"
            }
        }
    }

    /// A photo to store, and which kind it is.
    struct Photo {
        var captured: CapturedPhoto
        var isBefore: Bool
    }

    struct Outcome {
        /// The record written; deleted again if the save failed and made it.
        var record: ServiceRecord
        /// Photos `StopPhoto.make` couldn't store.
        var photosNotAdded: Int
        /// An invoice was asked for and not made: the job was put on hold
        /// while the sheet was open. The work is saved.
        var isHeld = false
        /// nil: saved. Otherwise what to say; everything was taken back.
        var failure: SaveOrAlert.Failure?
    }

    /// What the save-failed alert says before the system's message.
    nonisolated static let notSavedLine = "What you recorded wasn't saved, and the sheet is still open to try again."

    /// Saves `recording` and `notes` for `stop`, with `photos` and the
    /// `invoice` asked for (billed under `contract`, as Bill Unbilled Work
    /// would). `opened`: the record as the sheet opened, which a helper's report
    /// may have changed since. `save` is the context's save; tests pass one that fails.
    static func save(_ recording: StopRecording, notes: String, photos: [Photo], invoice choice: Invoice,
                     contract: Contract?, for stop: RouteStop, of client: Client, run: UUID, operatorID: String,
                     startedAt: Date, runDay: Date?, opened: ServiceLog.Opened? = nil, line: String = notSavedLine,
                     in context: ModelContext,
                     save: (ModelContext) throws -> Void = { try $0.save() }) -> Outcome {
        var attempt = StopRecordingAttempt(stop, of: client, run: run, startedAt: startedAt,
                                           runDay: runDay, in: context)
        let record = ServiceLog.saveRecording(recording, notes: notes, for: stop, of: client, run: run,
                                              operatorID: operatorID, startedAt: startedAt,
                                              runDay: runDay, in: context)
        attempt.record = record
        let added = insert(photos, operatorID: operatorID, clientID: client.id.uuidString,
                           routeID: stop.route?.id.uuidString ?? "", recordID: record.id.uuidString, in: context)
        attempt.photos = added.inserted
        // Billed as its contract says: nothing for work it covers, its price per visit.
        let isHeld = choice != .none && isHeld(record, since: opened, in: context)
        if choice != .none, !isHeld, ServiceLog.invoice(of: record, in: context) == nil,
           let proposal = ServiceLog.invoice(record, recording: recording, under: contract, client: client,
                                             operatorID: operatorID, notes: notes, in: context) {
            attempt.invoice = proposal
            if choice == .sent { DocumentSent.markSent(proposal, in: context) }
        }
        if let opened { ServiceLog.takeInReport(on: record, since: opened) }
        // Saved before it says done. On a failure what this attempt wrote is
        // taken back, so trying again, or leaving, doesn't keep it.
        let failure = SaveOrAlert.attempt(line: line, save: { try save(context) },
                                          undo: { attempt.undo(in: context) })
        return Outcome(record: record, photosNotAdded: added.notAdded, isHeld: isHeld, failure: failure)
    }

    /// Put on hold since the sheet opened, and on no invoice: none is made
    /// until the owner has seen why, as on the job's page.
    private static func isHeld(_ record: ServiceRecord, since opened: ServiceLog.Opened?, in context: ModelContext) -> Bool {
        guard let opened, ServiceLog.hasUnseenHold(record, since: opened) else { return false }
        return ServiceLog.invoice(of: record, in: context) == nil
    }

    /// What a visit-mode save did.
    struct VisitOutcome {
        var record: ServiceRecord
        /// The invoice this save made, if any.
        var invoice: Proposal?
        /// An invoice was asked for and the visit had none, but there was
        /// nothing to bill: the work is saved.
        var nothingToBill: Bool
        /// As `Outcome.isHeld`.
        var isHeld = false
        var photosNotAdded: Int
        /// nil: saved. Otherwise what to say; everything was taken back.
        var failure: SaveOrAlert.Failure?
    }

    /// Record Services' visit-mode Save: `ServiceLog.saveVisitRecording`
    /// (completing a scheduled visit as Complete does), `photos`, and the
    /// `invoice` asked for, made by the same `ServiceLog.invoice` a stop's
    /// is. Saved before it says done; on a failure everything this save did
    /// is taken back (`VisitRecordingAttempt`): the completion, the series'
    /// next visit, the record, the invoice, the sent mark and the photos, so
    /// Try Again saves what's on screen then. `save` is the context's save;
    /// tests pass one that fails.
    static func saveVisit(_ recording: StopRecording, notes: String, photos: [Photo], invoice choice: Invoice,
                          contract: Contract?, for visit: ScheduledVisit, of client: Client, operatorID: String,
                          opened: ServiceLog.Opened? = nil, now: Date = .now, in context: ModelContext,
                          save: (ModelContext) throws -> Void = { try $0.save() }) -> VisitOutcome {
        var attempt = VisitRecordingAttempt(visit, of: client, in: context)
        let record = ServiceLog.saveVisitRecording(recording, notes: notes, for: visit, client: client,
                                                   operatorID: operatorID, now: now, in: context)
        attempt.record = record
        let added = insert(photos, operatorID: operatorID, clientID: client.id.uuidString, routeID: "",
                           recordID: record.id.uuidString, in: context)
        attempt.photos = added.inserted
        var made: Proposal?
        var nothingToBill = false
        let isHeld = choice != .none && isHeld(record, since: opened, in: context)
        if choice != .none, !isHeld, ServiceLog.invoice(of: record, in: context) == nil {
            if let proposal = ServiceLog.invoice(record, recording: recording, under: contract, client: client,
                                                 operatorID: operatorID, notes: notes, now: now, in: context) {
                attempt.invoice = proposal
                if choice == .sent { DocumentSent.markSent(proposal, in: context, now: now) }
                made = proposal
            } else {
                nothingToBill = true
            }
        }
        if let opened { ServiceLog.takeInReport(on: record, since: opened) }
        let failure = SaveOrAlert.attempt(line: notSavedLine, save: { try save(context) },
                                          undo: { attempt.undo(in: context) })
        return VisitOutcome(record: record, invoice: made, nothingToBill: nothingToBill, isHeld: isHeld,
                            photosNotAdded: added.notAdded, failure: failure)
    }

    /// The route card's Camera: `photo` saved as an "after" photo on the
    /// stop's record, through `save`, with the stop's notes and services as
    /// they are (`current`): nothing else on the record changes.
    static func savePhoto(_ photo: CapturedPhoto, catalog: [ServiceItem], for stop: RouteStop, of client: Client,
                          run: UUID, operatorID: String, startedAt: Date, runDay: Date?,
                          in context: ModelContext,
                          save: (ModelContext) throws -> Void = { try $0.save() }) -> Outcome {
        let now = current(for: stop, of: client, catalog: catalog, operatorID: operatorID, run: run,
                          startedAt: startedAt, runDay: runDay, in: context)
        return Self.save(now.recording, notes: now.notes, photos: [Photo(captured: photo, isBefore: false)],
                         invoice: .none, contract: nil, for: stop, of: client, run: run, operatorID: operatorID,
                         startedAt: startedAt, runDay: runDay,
                         line: "The photo wasn't saved.", in: context, save: save)
    }

    /// Record Services as it opens for `stop`: the stop's notes (else the
    /// record's) and, from its saved record, every line as it is
    /// (`StopRecording.loading`). Saved unchanged, it changes nothing.
    static func current(for stop: RouteStop, of client: Client, catalog: [ServiceItem], operatorID: String,
                        run: UUID, startedAt: Date, runDay: Date?,
                        in context: ModelContext) -> (recording: StopRecording, notes: String) {
        let services = ServiceLog.activeServices(catalog, operatorID: operatorID)
        let zones = Place.zones(of: client, propertyID: stop.propertyID)
        var notes = stop.completedNotes
        var onStop = StopRecording(services: services, zones: zones)
        onStop.selectedIDs = Set(stop.completedServiceIDs)
        guard let record = ServiceLog.existingRecordForStop(stop, of: client, run: run, startedAt: startedAt,
                                                            runDay: runDay, in: context)
        else { return (onStop, notes) }
        if notes.isEmpty { notes = record.notes }
        guard !record.lines.isEmpty else { return (onStop, notes) }
        return (StopRecording.loading(record.lines, services: services, zones: zones), notes)
    }

    /// `photos` as records of this work. Returns those inserted, and how
    /// many couldn't be (StopPhoto.make couldn't store them).
    static func insert(_ photos: [Photo], operatorID: String, clientID: String, routeID: String, recordID: String,
                       in context: ModelContext) -> (inserted: [StopPhoto], notAdded: Int) {
        var inserted: [StopPhoto] = []
        var notAdded = 0
        for photo in photos {
            guard let made = StopPhoto.make(from: photo.captured, isBefore: photo.isBefore, operatorID: operatorID,
                                            clientID: clientID, routeID: routeID, recordID: recordID) else {
                notAdded += 1
                continue
            }
            context.insert(made)
            inserted.append(made)
        }
        return (inserted, notAdded)
    }

    /// How many photos the stop's record has this run: the card's Camera count.
    static func photoCount(for stop: RouteStop, of client: Client, run: UUID, startedAt: Date, runDay: Date?,
                           in context: ModelContext) -> Int {
        guard let record = ServiceLog.existingRecordForStop(stop, of: client, run: run, startedAt: startedAt,
                                                            runDay: runDay, in: context) else { return 0 }
        return ServiceLog.photos(of: record, in: context).count
    }
}
