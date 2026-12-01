import Foundation
import SwiftData

/// An invoice's own date: the one rule for it (2.0). The PDF's "Date:", the
/// terms its due line states, and the export's Invoice Date all read it here.
///
/// An invoice used to have no date of its own: its PDF printed the day the
/// record was made, so a proposal converted weeks later, or a draft sent days
/// after it was made, went out with an old date. Now every new invoice gets
/// `invoiceDate` (the day it's made, or converted), and sending a draft moves
/// it to the send day unless the business set it by hand (Joe, 2026-11-30).
///
/// An invoice from before has none, and shows exactly what it showed before:
/// the day it was made, with its due line's terms counted as they were (from
/// that day and the day it was sent). So an old invoice reprints and exports
/// the same, sent or not, and nothing rewrites those records. A draft from
/// before is dated when it's sent, as a new one is. A proposal's date is the
/// day it was made, as before.
///
/// `nonisolated`: plain date choices, used from tests and the PDF.
nonisolated enum InvoiceDates {
    /// A document's date, and the send day its due line's terms are also
    /// weighed against (InvoiceTerms.statedTerms). An invoice with its own
    /// `invoiceDate`: that date, and terms from it alone. One with none (from
    /// before, any status): the day it was made and its send day, as the PDF
    /// and export always read it. A proposal: the day it was made.
    static func dates(isInvoice: Bool, invoiceDate: Date?, sentAt: Date?,
                      createdAt: Date) -> (date: Date, termsSent: Date?) {
        guard isInvoice else { return (createdAt, nil) }
        if let invoiceDate { return (invoiceDate, nil) }
        return (createdAt, sentAt)
    }

    /// The date of a document (dates, above): the screen, the PDF's "Date:"
    /// and the export's Invoice Date.
    static func date(isInvoice: Bool, invoiceDate: Date?, sentAt: Date?, createdAt: Date) -> Date {
        dates(isInvoice: isInvoice, invoiceDate: invoiceDate, sentAt: sentAt, createdAt: createdAt).date
    }

    /// `document`'s dates (above).
    @MainActor
    static func dates(of document: Proposal) -> (date: Date, termsSent: Date?) {
        dates(isInvoice: document.isInvoice, invoiceDate: document.invoiceDate,
              sentAt: document.invoiceSentAt, createdAt: document.createdAt)
    }

    /// `document`'s date (above).
    @MainActor
    static func date(of document: Proposal) -> Date { dates(of: document).date }

    /// A new invoice is dated `now`, a default that sending moves. Every way
    /// an invoice is made (the builder, Record Services, Bill Unbilled Work, a
    /// contract payment, Convert to Invoice, Revise) dates it here.
    @MainActor
    static func dateNew(_ invoice: Proposal, now: Date) {
        invoice.invoiceDate = now
        invoice.invoiceDateSetByHand = false
    }

    /// Whether a draft's date still follows the send day: a draft (not sent,
    /// paid or void) whose date wasn't set by hand. A sent invoice's date
    /// changes only by Revise.
    @MainActor
    static func followsSendDay(_ invoice: Proposal) -> Bool {
        invoice.isInvoice && !invoice.invoiceDateSetByHand && invoice.invoiceSentAt == nil
            && invoice.invoicePaidAt == nil && invoice.voidedAt == nil
    }

    /// Before a draft invoice's PDF is shared: one whose date still follows
    /// the send day is dated `now`, so the PDF that goes out carries the day
    /// it's sent. True when it changed the date (the caller makes the PDF
    /// again). Anything else is left as it is. Every share entry point
    /// (the document's page, the documents list, the client's page) calls it.
    @MainActor
    @discardableResult
    static func prepareToShare(_ document: Proposal, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard followsSendDay(document) else { return false }
        if let current = document.invoiceDate, calendar.isDate(current, inSameDayAs: now) { return false }
        document.invoiceDate = now
        return true
    }

    /// The due date an invoice takes when it goes out on `now`, or nil when
    /// it keeps its own. One with none is due on the business's terms from
    /// that day; a draft due before that day (due on receipt, made Monday
    /// and sent Thursday) is due that day, or it would be overdue the moment
    /// it went out. A due date on or after that day is kept.
    ///
    /// Mark Sent applies it (DocumentSent.markSent), and so does getting a
    /// draft ready to share, email or text (DocumentSends.prepare), so the
    /// PDF and the message carry the date the invoice will have, and Mark
    /// Sent then finds nothing left to change.
    @MainActor
    static func dueOnSend(_ invoice: Proposal, now: Date, calendar: Calendar = .current,
                          in context: ModelContext) -> Date? {
        guard let due = invoice.invoiceDueDate else {
            return InvoiceTerms.dueDate(from: now, operatorID: invoice.operatorID, in: context)
        }
        let isDraft = invoice.invoiceSentAt == nil && invoice.invoicePaidAt == nil && invoice.voidedAt == nil
        guard isDraft, calendar.startOfDay(for: due) < calendar.startOfDay(for: now) else { return nil }
        return InvoiceTerms.dueDate(from: now, days: 0, calendar: calendar)
    }
}
