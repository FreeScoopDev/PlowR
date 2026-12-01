import Foundation

/// What an editor's form holds, compared with the copy it opened with: the
/// sheet guard (`asksBeforeDiscarding`) and Business Profile's Back
/// (`asksBeforeLeaving`) ask before dropping it only when they differ.
/// Each keeps only what the editor would save, so a choice made and taken
/// back again isn't a change.

/// New Proposal and New Invoice (ProposalBuilderView).
nonisolated struct ProposalFields: Equatable {
    struct CustomLine: Equatable {
        var name: String
        var amount: String
        var notes: String
    }

    var selections: Set<String>
    /// Typed prices and line notes of the lines picked only: a line unticked
    /// keeps its typed price on screen, but it isn't on the document.
    var amounts: [String: String]
    var lineNotes: [String: String]
    var customLines: [CustomLine]
    var notes: String
    var discount: String
    var taxRate: String
    var disclaimer: String
    /// Nil unless the validity date is on.
    var validUntil: Date?
    var invoiceDueDate: Date
    var grouped: Bool

    init(selections: Set<String>, amounts: [String: String], lineNotes: [String: String],
         customLines: [CustomLine], notes: String, discount: String, taxRate: String, disclaimer: String,
         validUntilEnabled: Bool, validUntil: Date, invoiceDueDate: Date, grouped: Bool) {
        self.selections = selections
        self.amounts = amounts.filter { selections.contains($0.key) }
        self.lineNotes = lineNotes.filter { selections.contains($0.key) && !$0.value.isEmpty }
        self.customLines = customLines
        self.notes = notes
        self.discount = discount
        self.taxRate = taxRate
        self.disclaimer = disclaimer
        self.validUntil = validUntilEnabled ? validUntil : nil
        self.invoiceDueDate = invoiceDueDate
        self.grouped = grouped
    }
}

/// Schedule Visit and Edit Visit (AddVisitView).
nonisolated struct VisitFields: Equatable {
    var clientID: String?
    var placeID: String
    var date: Date
    var minutes: Int
    var notes: String
    var afterHoursMultiplier: Double?
    var reasonPreset: String
    var customReason: String
    var serviceIDs: Set<String>
    /// Nil when it doesn't repeat: how it would have repeated isn't saved.
    var recurrence: Recurrence?

    struct Recurrence: Equatable {
        var type: RecurrenceType
        var interval: Int
        var endDate: Date?
        var weekdays: Set<Int>
    }

    init(clientID: String?, placeID: String, date: Date, minutes: Int, notes: String,
         isAfterHours: Bool, afterHoursMultiplier: Double, reasonPreset: String, customReason: String,
         serviceIDs: Set<String>, isRecurring: Bool, recurrenceType: RecurrenceType, recurrenceInterval: Int,
         hasEndDate: Bool, recurrenceEndDate: Date, recurrenceWeekdays: Set<Int>) {
        self.clientID = clientID
        self.placeID = placeID
        self.date = date
        self.minutes = minutes
        self.notes = notes
        self.afterHoursMultiplier = isAfterHours ? afterHoursMultiplier : nil
        self.reasonPreset = reasonPreset
        self.customReason = customReason
        self.serviceIDs = serviceIDs
        recurrence = isRecurring
            ? Recurrence(type: recurrenceType, interval: recurrenceInterval,
                         endDate: hasEndDate ? recurrenceEndDate : nil, weekdays: recurrenceWeekdays)
            : nil
    }
}

/// Settings > Business Profile (BusinessProfileView).
nonisolated struct BusinessProfileFields: Equatable {
    var companyName = ""
    var phone = ""
    var email = ""
    var tagline = ""
    var licenseNumber = ""
    var taxNumber = ""
    var address = ""
    var paymentTerms: Int?
    var seasonStartMonth = 0
    var defaultDisclaimer = ""
    var defaultTaxRate = ""
    var colorPDFs = true
    /// The accent as saved (hex): Color itself compares unreliably.
    var accentHex = ""
    var compactHeader = false
    var logoData: Data?

    /// Save needs a business name and a tax rate it can read.
    var canSave: Bool { !companyName.isEmpty && Proposal.readTaxRate(defaultTaxRate) != nil }

    /// Why Save can't, for Back's question: nil when it can.
    var cantSaveMessage: String? {
        if companyName.isEmpty { return "A business name is needed to save. Add one, or discard your changes." }
        if Proposal.readTaxRate(defaultTaxRate) == nil {
            return "The sales tax rate needs to be from 0 to 100 to save. Fix it, or discard your changes."
        }
        return nil
    }

    /// The note under the name: shown when Save is off for want of a name
    /// and something else was changed.
    func needsNameNote(comparedWith start: Self) -> Bool {
        companyName.isEmpty && self != start
    }
}
