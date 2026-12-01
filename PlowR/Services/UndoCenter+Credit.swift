import Foundation
import SwiftData

/// Undo for client credit (ClientCredits): giving it, applying it to an
/// invoice, and taking it off one. Each ends the offer before, does the
/// action, saves, and offers to take it back; undo is refused (`.changed`,
/// nothing touched) once what it did was changed since.
extension UndoCenter {
    /// Gives `client` credit by hand. Undo takes the entry away again, if
    /// it's unchanged and none of it was used since.
    @discardableResult
    func giveCredit(_ amount: Double, kind: ClientCredit.Kind, note: String, date: Date, to client: Client,
                    now: Date = .now) -> ClientCredit? {
        end()
        guard let context, !client.isGone,
              let row = ClientCredits.give(amount, kind: kind, note: note, date: date, to: client, in: context, now: now)
        else { return nil }
        try? context.save()
        let given = row.amount
        offer(title: "Gave \(client.name) \(Money.text(given)) credit", systemImage: PlowRSymbol.payment.name,
              accessibilityLabel: "Undo giving credit",
              undo: { [weak self] in
                  guard let context = self?.context else { return .nothingToUndo }
                  guard !row.isGone, row.amount == given, ClientCredits.removeGiven(row, in: context) else {
                      return .changed
                  }
                  try? context.save()
                  return .undone
              })
        return row
    }

    /// Applies `amount` of the client's credit to `invoice` (only on the
    /// user's tap). Undo puts the credit and the invoice back as they were.
    @discardableResult
    func applyCredit(_ amount: Double, to invoice: Proposal, now: Date = .now) -> Bool {
        end()
        guard let context, !invoice.isGone,
              let applied = ClientCredits.apply(amount, to: invoice, in: context, now: now) else { return false }
        try? context.save()
        offer(title: applied.title, systemImage: PlowRSymbol.payment.name,
              accessibilityLabel: Self.applyingCreditLabel,
              undo: { [weak self] in
                  guard let context = self?.context else { return .nothingToUndo }
                  return ClientCredits.undo(applied, in: context)
              })
        return true
    }

    /// The Undo of credit applied: its toast's VoiceOver label.
    static let applyingCreditLabel = "Undo applying credit"

    /// A document went to its client after credit was applied: that Undo
    /// ends, since the client has been told the lower balance. Any other
    /// offer is left as it is.
    func endCreditUndo() {
        guard offer?.accessibilityLabel == Self.applyingCreditLabel else { return }
        end()
    }

    /// Takes the credit off `invoice` (Remove): the client's again. Undo
    /// applies the same amount again, dated as it was (so the invoice's paid
    /// date comes back too), while the client still has it and the invoice
    /// still owes it.
    func removeCredit(from invoice: Proposal, now: Date = .now) {
        end()
        guard let context, !invoice.isGone else { return }
        let amount = invoice.creditApplied
        guard amount > 0, let dated = ClientCredits.counting(invoice.liveCreditUses)?.date else { return }
        ClientCredits.remove(from: invoice, in: context)
        try? context.save()
        let name = invoice.invoiceNumber.isEmpty ? "the invoice" : invoice.invoiceNumber
        offer(title: "Removed \(Money.text(amount)) credit from \(name)", systemImage: PlowRSymbol.payment.name,
              accessibilityLabel: "Undo removing credit",
              undo: { [weak self] in
                  guard let context = self?.context, !invoice.isGone, invoice.liveCreditUses.isEmpty,
                        ClientCredits.apply(amount, to: invoice, in: context, now: dated) != nil else { return .changed }
                  try? context.save()
                  return .undone
              })
    }
}
