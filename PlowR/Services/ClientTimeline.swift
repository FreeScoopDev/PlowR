import Foundation
import SwiftData

/// Everything that's happened with a client, and what's coming, in one list:
/// jobs done (the Service Log), stops a helper passed, visits ahead or missed, quotes and invoices
/// (made, sent, paid), texts sent and photos, newest first. It was spread over the
/// client's page, their Service History, Documents, the Schedule and the
/// photo gallery.
enum ClientTimeline {
    struct Event: Identifiable, Equatable {
        let id: String
        let date: Date
        let kind: ClientTimelineKind
        let title: String
        var detail: String = ""
        var amount: Double?
    }

    /// The client's events, newest first. A visit completed is its job, not
    /// a second event; a visit not done by today is "missed". Visits and
    /// photos in `hiding` (a delete held back for its Undo, UndoCenter) are left out.
    static func events(for client: Client, now: Date = .now, calendar: Calendar = .current,
                       hiding pending: Set<PersistentIdentifier> = [], in context: ModelContext) -> [Event] {
        let id = client.id.uuidString
        var events: [Event] = []

        for record in ServiceLog.records(ofClient: id, in: context) {
            let names = record.lines.map(\.name)
            events.append(Event(id: "job-\(record.id)", date: record.performedAt, kind: .job(recordID: record.id),
                                title: names.isEmpty ? "Job" : OneTapServices.englishList(names),
                                detail: [record.doneByText, record.routeName.isEmpty ? nil : "On \(record.routeName)"]
                                    .compactMap { $0 }.joined(separator: " · "),
                                amount: ServiceLog.knownTotal(of: record.lines)))
        }

        // Stops a helper passed. The business's own checks are on the contract's page.
        let checks = (try? context.fetch(FetchDescriptor<TriggerCheck>(
            predicate: #Predicate { $0.clientID == id && $0.performedByName != "" }))) ?? []
        for check in checks {
            events.append(Event(id: "check-\(check.id)", date: check.checkedAt, kind: .belowTrigger, title: "Below trigger",
                                detail: check.performedByName))
        }
        for missed in CrewPasses.missedStops(ofClient: id, in: context) {
            let who = missed.performedByName.isEmpty ? "You" : missed.performedByName
            events.append(Event(id: "missed-\(missed.id)", date: missed.reportedAt, kind: .missedStop, title: "Couldn't service",
                                detail: missed.reason.isEmpty ? who : "\(who): \(missed.reason)"))
        }

        let visits = (try? context.fetch(FetchDescriptor<ScheduledVisit>(
            predicate: #Predicate { $0.clientID == id }))) ?? []
        let today = calendar.startOfDay(for: now)
        for visit in visits where !pending.contains(visit.persistentModelID) {
            let reason = visit.visitReason.isEmpty ? "Visit" : visit.visitReason
            let kind: ClientTimelineKind? = switch visit.status {
            case .completed: nil
            case .skipped: .skippedVisit
            case .cancelled: .cancelledVisit
            case .scheduled: visit.scheduledDate >= today ? .upcomingVisit : .missedVisit
            }
            guard let kind else { continue }
            events.append(Event(id: "visit-\(visit.id)", date: visit.scheduledDate, kind: kind, title: reason))
        }

        let documents = (try? context.fetch(FetchDescriptor<Proposal>(
            predicate: #Predicate { $0.clientID == id }))) ?? []
        for document in documents {
            let number = document.invoiceNumber
            if document.isInvoice {
                events.append(Event(id: "made-\(document.id)", date: document.createdAt,
                                    kind: .invoiceMade(documentID: document.id), title: "Invoice \(number)",
                                    amount: document.total))
                if let sent = document.invoiceSentAt {
                    events.append(Event(id: "sent-\(document.id)", date: sent,
                                        kind: .invoiceSent(documentID: document.id), title: "Sent \(number)"))
                }
                // Each payment on the day it came; paid in full, the invoice
                // is marked paid, with the amount only when no payments show it.
                // Its tip and credit kept show in its detail; the amount is
                // what went toward the invoice.
                for payment in document.sortedPayments {
                    let extra = [payment.tipAmount > 0 ? "+ \(Money.text(payment.tipAmount)) tip" : "",
                                 payment.keptAsCredit > 0 ? "+ \(Money.text(payment.keptAsCredit)) kept as credit" : ""]
                    events.append(Event(id: "payment-\(payment.id)", date: payment.receivedAt,
                                        kind: .payment(documentID: document.id), title: "Payment on \(number)",
                                        detail: ([payment.method, payment.note] + extra).filter { !$0.isEmpty }
                                            .joined(separator: " · "),
                                        amount: payment.amount))
                }
                // A voided invoice isn't "Paid": what came in shows as payments
                // (moved to its revision, or kept on it), never twice.
                if let paid = document.invoicePaidAt, document.voidedAt == nil {
                    events.append(Event(id: "paid-\(document.id)", date: paid,
                                        kind: .invoicePaid(documentID: document.id), title: "Paid \(number)",
                                        amount: document.sortedPayments.isEmpty ? document.total : nil))
                }
            } else {
                events.append(Event(id: "quote-\(document.id)", date: document.createdAt,
                                    kind: .quote(documentID: document.id), title: "Quote", amount: document.total))
            }
        }

        // Client credit given by hand, and used on invoices (ClientCredits).
        for entry in ClientCredits.entries(clientID: id, in: context) {
            switch entry.source {
            case .given(let kind):
                events.append(Event(id: entry.id, date: entry.date, kind: .creditGiven,
                                    title: "Credit given: \(kind.title)", detail: entry.note, amount: entry.amount))
            case .applied:
                events.append(Event(id: entry.id, date: entry.date, kind: .creditApplied(documentID: entry.invoiceID),
                                    title: "Credit applied to \(entry.invoiceNumber)", amount: -entry.amount))
            case .kept:
                continue   // in its payment's detail
            }
        }

        // Texts sent from PlowR (TextLog), as drafted.
        for text in TextLog.texts(ofClient: id, in: context) {
            let body = text.body.replacingOccurrences(of: "\n", with: " ")
            events.append(Event(id: "text-\(text.id)", date: text.sentAt, kind: .text,
                                title: TextLog.Kind(rawValue: text.kind)?.title ?? "Text sent",
                                detail: body.count > 80 ? String(body.prefix(79)) + "…" : body))
        }

        let photos = ((try? context.fetch(FetchDescriptor<StopPhoto>(
            predicate: #Predicate { $0.clientID == id }))) ?? [])
            .filter { !pending.contains($0.persistentModelID) }
        for (day, onDay) in Dictionary(grouping: photos, by: { calendar.startOfDay(for: $0.takenAt) }) {
            let latest = onDay.map(\.takenAt).max() ?? day
            events.append(Event(id: "photos-\(Int(day.timeIntervalSinceReferenceDate))", date: latest,
                                kind: .photos(count: onDay.count),
                                title: "\(onDay.count) photo\(onDay.count == 1 ? "" : "s")"))
        }

        return events.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id }
    }
}

/// What a timeline event is.
enum ClientTimelineKind: Equatable {
    case job(recordID: UUID)
    /// Stops a helper passed: a check below trigger, and one not serviced.
    case belowTrigger, missedStop
    case upcomingVisit, missedVisit, skippedVisit, cancelledVisit
    case quote(documentID: UUID)
    case invoiceMade(documentID: UUID), invoiceSent(documentID: UUID), invoicePaid(documentID: UUID)
    case payment(documentID: UUID)
    /// Client credit given by hand, and used on an invoice.
    case creditGiven
    case creditApplied(documentID: UUID?)
    case text
    case photos(count: Int)
}
