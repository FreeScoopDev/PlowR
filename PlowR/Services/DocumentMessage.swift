import Foundation

/// The subject and message an invoice or proposal is emailed or texted
/// with (Email and Text on its page, and the share sheet when Mail or
/// Messages can't send). One builder, so every way of sending says the same.
///
/// The amount is the PDF's own last figure (`PDFGenerator.closingRows`:
/// TOTAL DUE, BALANCE DUE after credit and payments, TOTAL on a proposal),
/// written with `Money.text`: the message can never ask for a different
/// amount than the PDF attached to it.
enum DocumentMessage {
    struct Message: Equatable {
        let subject: String
        let body: String
    }

    static func make(for document: Proposal, companyName: String, payLink: URL?,
                     locale: Locale = .current, calendar: Calendar = .current) -> Message {
        let company = companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let isInvoice = document.isInvoice
        let number = document.invoiceNumber
        let from = company.isEmpty ? "" : " from \(company)"
        let subject = isInvoice ? "Invoice \(number)\(from)" : "Quote\(from)"

        func day(_ date: Date) -> String {
            var style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar)
            style.timeZone = calendar.timeZone
            return date.formatted(style)
        }

        let rows = PDFGenerator.closingRows(for: document, isInvoice: isInvoice) ?? []
        let amount = Money.text(rows.last?.value ?? 0)
        var opening = "\(greeting(document.clientName)), "
        if isInvoice, document.invoicePaidAt != nil, document.voidedAt == nil {
            // Paid in full (credit can pay it while it's being sent): its
            // total, as the PDF's Total row prints it, and nothing to pay.
            let total = Money.text(rows.first?.value ?? document.total)
            opening += "here's invoice \(number) for \(total), paid in full"
        } else if isInvoice {
            // Paid in part or with credit used: the balance, as the PDF's
            // BALANCE DUE row says it.
            let balance = rows.count > 1 && rows.last?.label == "BALANCE DUE"
            opening += balance ? "here's invoice \(number) with a balance of \(amount)"
                               : "here's invoice \(number) for \(amount)"
            if let due = document.invoiceDueDate { opening += ", due \(day(due))" }
        } else {
            opening += "here's your quote for \(amount)"
            if let until = document.validUntil { opening += ", valid until \(day(until))" }
        }
        var lines = [opening + "."]
        // A proposal isn't paid yet: no pay link.
        if isInvoice, document.balanceDue > 0, let payLink { lines.append(payLine(payLink)) }
        lines.append(company.isEmpty ? "Thank you!" : "Thank you, \(company)")
        return Message(subject: subject, body: lines.joined(separator: "\n\n"))
    }

    /// The pay link's own line, here and in a payment reminder (InvoiceReminders).
    nonisolated static func payLine(_ payLink: URL) -> String { "Pay online: \(payLink.absoluteString)" }

    /// "Hi Dana" for Dana Smith; "Hi" with no name on file.
    nonisolated static func greeting(_ clientName: String) -> String {
        let first = clientName.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        return first.isEmpty ? "Hi" : "Hi \(first)"
    }
}
