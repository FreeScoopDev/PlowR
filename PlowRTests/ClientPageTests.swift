//
//  ClientPageTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// The client page's rules (ClientPageRules) and its Delete Client
/// (ClientDeletion): what the Invoice and Proposal tiles open, Preferred
/// Payment's choices, the typed Default Discount, when Edit details has
/// changes to lose, and deleting through the shared dialog's action.
@MainActor
struct ClientPageTests {
    /// Kept: a container that goes away resets its context.
    let container: ModelContainer
    let context: ModelContext
    let pat: Client

    init() throws {
        container = try ModelContainer(
            for: Client.self, PlowRoute.self, RouteStop.self, ScheduledVisit.self,
            Proposal.self, ProposalLineItem.self, StopPhoto.self, ServiceRecord.self, PaymentMethod.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        context = container.mainContext
        pat = Client(name: "Pat Doe", phone: "555-0100", address: "1 Main St", operatorID: "op")
        context.insert(pat)
        try context.save()
    }

    private func invoice(_ number: String, daysAgo: Double = 0) -> Proposal {
        let document = Proposal(operatorID: "op", client: pat)
        document.invoiceNumber = number
        document.createdAt = Date().addingTimeInterval(-daysAgo * 86_400)
        context.insert(document)
        return document
    }

    private func proposal(daysAgo: Double = 0) -> Proposal {
        let document = Proposal(operatorID: "op", client: pat)
        document.createdAt = Date().addingTimeInterval(-daysAgo * 86_400)
        context.insert(document)
        return document
    }

    // MARK: - Invoice and Proposal tiles

    @Test func noDocumentsOpensTheBuilder() {
        let invoiceTile = ClientPageRules.newDocument(invoice: true, among: [])
        let proposalTile = ClientPageRules.newDocument(invoice: false, among: [])
        #expect(invoiceTile == .builder)
        #expect(proposalTile == .builder)
    }

    /// Both input orders: the newer first, so taking the last would fail,
    /// and the older first, so taking the first would fail.
    @Test func aDraftInvoiceIsOfferedTheNewestFirst() {
        let older = invoice("INV-1001", daysAgo: 3)
        let newer = invoice("INV-1002", daysAgo: 1)
        #expect(ClientPageRules.newDocument(invoice: true, among: [newer, older]) == .askAbout(newer))
        #expect(ClientPageRules.newDocument(invoice: true, among: [older, newer]) == .askAbout(newer))
        #expect(ClientPageRules.openDraftTitle(newer) == "Open Draft INV-1002")
    }

    @Test func aSentInvoiceIsARecordSoTheBuilderOpens() {
        let sent = invoice("INV-1001")
        sent.invoiceSentAt = Date()
        let outcome = ClientPageRules.newDocument(invoice: true, among: [sent])
        #expect(outcome == .builder)
    }

    /// Paid but never sent (paid on the spot): still editable in place, but
    /// paid, so it isn't offered.
    @Test func aPaidInvoiceIsNotOffered() {
        let paid = invoice("INV-1001")
        paid.invoicePaidAt = Date()
        #expect(InvoiceRecords.canEditInPlace(paid))
        let outcome = ClientPageRules.newDocument(invoice: true, among: [paid])
        #expect(outcome == .builder)
    }

    @Test func aVoidInvoiceIsNotOffered() {
        let void = invoice("INV-1001")
        void.voidedAt = Date()
        let outcome = ClientPageRules.newDocument(invoice: true, among: [void])
        #expect(outcome == .builder)
    }

    /// The Invoice tile looks only at invoices: a proposal, open, void or
    /// made into a contract, is never offered as a draft invoice, even the
    /// newest document.
    @Test func theInvoiceTileOffersOnlyADraftInvoice() {
        let draftInvoice = invoice("INV-1001", daysAgo: 2)
        let openProposal = proposal()
        let voidProposal = proposal()
        voidProposal.voidedAt = Date()
        let contracted = proposal()
        let contract = Contract(name: "Season", startDate: Date(), endDate: Date().addingTimeInterval(86_400 * 90),
                                operatorID: "op")
        contract.sourceProposalID = contracted.id.uuidString
        #expect(Contracts.madeFrom(contracted, among: [contract]) === contract)
        let documents = [openProposal, voidProposal, contracted, draftInvoice]
        let outcome = ClientPageRules.newDocument(invoice: true, among: documents)
        #expect(outcome == .askAbout(draftInvoice))
        let onlyProposals = ClientPageRules.newDocument(invoice: true, among: [openProposal, voidProposal, contracted])
        #expect(onlyProposals == .builder)
    }

    /// A proposal records no sending, so an unfinished one can't be told
    /// from one emailed weeks ago: the Proposal tile always opens the
    /// builder, whatever proposals (open, void, made into a contract) or
    /// draft invoices the client has.
    @Test func theProposalTileAlwaysOpensTheBuilder() {
        let draftInvoice = invoice("INV-1001")
        let openProposal = proposal()
        let oldProposal = proposal(daysAgo: 30)
        let voidProposal = proposal()
        voidProposal.voidedAt = Date()
        let contracted = proposal()
        let contract = Contract(name: "Season", startDate: Date(), endDate: Date().addingTimeInterval(86_400 * 90),
                                operatorID: "op")
        contract.sourceProposalID = contracted.id.uuidString
        for documents in [[openProposal], [oldProposal], [voidProposal], [contracted], [draftInvoice],
                          [openProposal, oldProposal, voidProposal, contracted, draftInvoice]] {
            #expect(ClientPageRules.newDocument(invoice: false, among: documents) == .builder)
        }
    }

    // MARK: - Held for Undo

    private func undoCenter() -> UndoCenter {
        let center = UndoCenter(now: { Date() }, sleep: nil, announce: { _ in })
        center.configure(context: context)
        return center
    }

    /// The page's photo count and the gallery leave out a photo whose delete
    /// is waiting on Undo, and count it again once Undo takes it back.
    @Test func thePhotoCountLeavesOutAPhotoHeldForUndo() throws {
        let photos = (0..<3).map { _ in
            StopPhoto(operatorID: "op", clientID: pat.id.uuidString, routeID: "", isBefore: true, imageData: Data())
        }
        photos.forEach { context.insert($0) }
        try context.save()
        let center = undoCenter()
        #expect(ClientPageRules.shown(photos, undo: center).count == 3)
        center.delete(photos[1])
        #expect(ClientPageRules.shown(photos, undo: center).map(\.id) == [photos[0].id, photos[2].id])
        #expect(center.undo() == .undone)
        #expect(ClientPageRules.shown(photos, undo: center).count == 3)
    }

    /// Upcoming Visits and its See All leave out a visit whose delete is
    /// waiting on Undo, and one already past or no longer scheduled.
    @Test func upcomingVisitsLeaveOutAVisitHeldForUndo() throws {
        let now = Date()
        let visits = (1...4).map { day in
            ScheduledVisit(operatorID: "op", clientID: pat.id.uuidString, clientName: pat.name,
                           clientAddress: pat.address, scheduledDate: now.addingTimeInterval(Double(day) * 86_400))
        }
        visits.forEach { context.insert($0) }
        let past = ScheduledVisit(operatorID: "op", clientID: pat.id.uuidString, clientName: pat.name,
                                  clientAddress: pat.address, scheduledDate: now.addingTimeInterval(-86_400))
        context.insert(past)
        visits[3].status = .skipped
        try context.save()
        let center = undoCenter()
        let all = visits + [past]
        #expect(ClientPageRules.upcomingVisits(all, now: now, undo: center).map(\.id) == visits.prefix(3).map(\.id))
        center.delete(visits[0], scope: .thisVisit, among: all)
        #expect(ClientPageRules.upcomingVisits(all, now: now, undo: center).map(\.id) == [visits[1].id, visits[2].id])
    }

    // MARK: - Preferred Payment

    @Test func preferredPaymentListsTheBusinesssMethodsInTheirOrder() {
        let venmo = PaymentMethod(operatorID: "op", label: "Venmo", value: "@pat", methodType: "link")
        venmo.sortOrder = 1
        let cash = PaymentMethod(operatorID: "op", label: "Cash", value: "", methodType: "cash")
        cash.sortOrder = 0
        let off = PaymentMethod(operatorID: "op", label: "PayPal", value: "", methodType: "link")
        off.isActive = false
        let theirs = PaymentMethod(operatorID: "other", label: "Check", value: "", methodType: "check")
        let labels = ClientPageRules.paymentLabels([venmo, cash, off, theirs], operatorID: "op")
        #expect(labels == ["Cash", "Venmo"])

        let choices = ClientPageRules.paymentChoices(labels: labels, stored: "Venmo")
        let titles = choices.map(\.title)
        let tags = choices.map(\.tag)
        #expect(titles == ["Not set", "Cash", "Venmo"])
        #expect(tags == ["", "Cash", "Venmo"])
    }

    /// An older choice ("zelle") or a deleted method's label stays a choice,
    /// so opening and saving never changes it; never mapped to a similar name.
    @Test func aStoredValueMatchingNoMethodIsKept() {
        let labels = ["Zelle", "Venmo"]
        let old = ClientPageRules.paymentChoices(labels: labels, stored: "zelle")
        let oldLast = old.last
        #expect(old.count == 4)
        #expect(oldLast == ClientPageRules.PaymentChoice(tag: "zelle", title: "Zelle"))

        let deleted = ClientPageRules.paymentChoices(labels: labels, stored: "ACH Transfer")
        let deletedLast = deleted.last
        #expect(deletedLast == ClientPageRules.PaymentChoice(tag: "ACH Transfer", title: "ACH Transfer"))
    }

    @Test func notSetAddsNothing() {
        let choices = ClientPageRules.paymentChoices(labels: ["Cash"], stored: "")
        let tags = choices.map(\.tag)
        #expect(tags == ["", "Cash"])
        let none = ClientPageRules.paymentChoices(labels: [], stored: "")
        #expect(none.count == 1)
    }

    /// Recording a payment starts at the client's preferred method, a
    /// chosen method's label included, while the business still has it.
    @Test func aChosenMethodIsThePreferredMethod() {
        let venmo = PaymentMethod(operatorID: "op", label: "Venmo", value: "@pat", methodType: "link")
        let listed = Payments.methods([venmo])
        #expect(Payments.method(forPreferred: "Venmo", among: listed) == "Venmo")
        #expect(Payments.method(forPreferred: "cash", among: listed) == "Cash")
        #expect(Payments.method(forPreferred: "", among: listed) == "")
    }

    /// A preferred method since deleted (or turned off) isn't one of Paid
    /// By's choices: it starts on Not Recorded (""), its default, and Mark
    /// Paid records none, rather than a label the picker can't show. The
    /// older stored values ("zelle") are still named.
    @Test func aDeletedPreferredMethodFallsBackToNotRecorded() throws {
        let listed = Payments.methods([])
        #expect(Payments.method(forPreferred: "Venmo", among: listed) == "")
        #expect(Payments.method(forPreferred: "zelle", among: listed) == "Zelle")
        #expect(Payments.method(forPreferred: "card", among: listed) == "Card")

        let venmo = PaymentMethod(operatorID: "op", label: "Venmo", value: "@pat", methodType: "link")
        venmo.isActive = false
        let paypal = PaymentMethod(operatorID: "op", label: "PayPal", value: "", methodType: "link")
        let theirs = PaymentMethod(operatorID: "other", label: "Venmo", value: "", methodType: "link")
        context.insert(venmo)
        context.insert(paypal)
        context.insert(theirs)
        let bill = invoice("INV-1001")
        try context.save()
        pat.preferredPayment = "Venmo"
        #expect(Payments.preferredMethod(for: bill, in: context) == "")
        pat.preferredPayment = "PayPal"
        #expect(Payments.preferredMethod(for: bill, in: context) == "PayPal")
        pat.preferredPayment = "check"
        #expect(Payments.preferredMethod(for: bill, in: context) == "Check")
    }

    // MARK: - Default Discount

    @Test func discountIsReadAsTyped() {
        let blank = ClientPageRules.discount(typed: "")
        let spaces = ClientPageRules.discount(typed: "  ")
        let zero = ClientPageRules.discount(typed: "0")
        let dot = ClientPageRules.discount(typed: "7.5")
        let comma = ClientPageRules.discount(typed: "7,5")
        let hundred = ClientPageRules.discount(typed: "100")
        let over = ClientPageRules.discount(typed: "101")
        let negative = ClientPageRules.discount(typed: "-5")
        let letters = ClientPageRules.discount(typed: "ten")
        #expect(blank == 0)
        #expect(spaces == 0)
        #expect(zero == 0)
        #expect(dot == 7.5)
        #expect(comma == 7.5)
        #expect(hundred == 100)
        #expect(over == nil)
        #expect(negative == nil)
        #expect(letters == nil)
    }

    @Test func discountShowsWithoutTrailingZeros() {
        #expect(ClientPageRules.discountText(0) == "")
        #expect(ClientPageRules.discountText(10) == "10")
        #expect(ClientPageRules.discountText(7.5) == "7.5")
        #expect(ClientPageRules.discountText(33.33) == "33.33")
    }

    /// A typed discount keeps two decimal places, and shows as many.
    @Test func aTypedDiscountIsRoundedToTwoPlaces() {
        let thirds = ClientPageRules.discount(typed: "33.33333")
        let up = ClientPageRules.discount(typed: "12,346")
        #expect(thirds == 33.33)
        #expect(up == 12.35)
    }

    /// Typed, saved and reopened, the discount reads as unchanged.
    @Test func aSavedDiscountReopensUnchanged() throws {
        for typed in ["33.33333", "7,5", "12.345", "0.004", "100"] {
            var draft = ClientDraft(pat)
            let percent = try #require(ClientPageRules.discount(typed: typed))
            draft.defaultDiscountPercent = percent
            draft.applyExceptAddressAndActive(to: pat)
            let reopened = ClientDraft(pat)
            #expect(reopened == draft, "\(typed)")
            let text = ClientPageRules.discountText(pat.defaultDiscountPercent)
            #expect(!ClientPageRules.hasChanges(reopened, saved: ClientDraft(pat), discountText: text), "\(typed)")
            #expect(ClientPageRules.discount(typed: text) == pat.defaultDiscountPercent, "\(typed)")
        }
    }

    /// Comped hides the discount field: text left there that can't be read
    /// neither holds Save off nor counts as a change.
    @Test func compedIgnoresTheDiscountText() {
        pat.defaultDiscountPercent = 10
        let saved = ClientDraft(pat)
        #expect(!ClientPageRules.canSave(saved, discountText: "abc"))
        var comped = saved
        comped.isComped = true
        #expect(ClientPageRules.canSave(comped, discountText: "abc"))
        #expect(ClientPageRules.discount(of: comped, typed: "abc") == 10)
        // Comped itself is the change; the text adds none.
        #expect(ClientPageRules.hasChanges(comped, saved: saved, discountText: "abc"))
        pat.isComped = true
        let savedComped = ClientDraft(pat)
        #expect(!ClientPageRules.hasChanges(savedComped, saved: savedComped, discountText: "abc"))
        #expect(ClientPageRules.hasChanges(saved, saved: saved, discountText: "abc"))
    }

    @Test func theClientExportKeepsTheDiscountsDecimals() {
        pat.defaultDiscountPercent = 7.5
        let csv = CSVExport.clients([pat], operatorID: "op")
        #expect(csv.contains(",7.5,"))
    }

    // MARK: - Edit details: changes

    @Test func anUntouchedSheetHasNoChanges() {
        pat.defaultDiscountPercent = 10
        let saved = ClientDraft(pat)
        let text = ClientPageRules.discountText(pat.defaultDiscountPercent)
        #expect(!ClientPageRules.hasChanges(saved, saved: saved, discountText: text))
        // "10.0" is the saved 10.
        #expect(!ClientPageRules.hasChanges(saved, saved: saved, discountText: "10.0"))
    }

    @Test func aChangedFieldOrDiscountIsAChange() {
        let saved = ClientDraft(pat)
        var renamed = saved
        renamed.name = "Pat Doe Jr"
        #expect(ClientPageRules.hasChanges(renamed, saved: saved, discountText: ""))
        #expect(ClientPageRules.hasChanges(saved, saved: saved, discountText: "5"))
        // Text that can't be read counts too: Cancel asks before dropping it.
        #expect(ClientPageRules.hasChanges(saved, saved: saved, discountText: "abc"))
    }

    // MARK: - Delete Client through the shared dialog

    @Test func theDialogOffersKeepOrDeleteWhenThereAreRecords() {
        var footprint = ClientRemoval.Footprint()
        #expect(ClientDeletion.choices(for: footprint, isActive: true) == [.delete, .markInactiveInstead])
        #expect(ClientDeletion.choices(for: footprint, isActive: false) == [.delete])
        footprint.documents = 1
        #expect(ClientDeletion.choices(for: footprint, isActive: false) == [.deleteKeepingRecords, .deleteEverything])
    }

    @Test func deleteKeepingRecordsDeletesVisitsAheadAndKeepsTheRest() throws {
        let ahead = ScheduledVisit(operatorID: "op", clientID: pat.id.uuidString, clientName: pat.name,
                                   clientAddress: pat.address, scheduledDate: Date().addingTimeInterval(86_400))
        let past = ScheduledVisit(operatorID: "op", clientID: pat.id.uuidString, clientName: pat.name,
                                  clientAddress: pat.address, scheduledDate: Date().addingTimeInterval(-86_400))
        context.insert(ahead)
        context.insert(past)
        let kept = invoice("INV-1001")
        try context.save()
        let pastID = past.id
        let keptID = kept.id

        ClientDeletion.perform(.deleteKeepingRecords, on: pat, in: context)

        let clients = try context.fetch(FetchDescriptor<Client>())
        let visits = try context.fetch(FetchDescriptor<ScheduledVisit>())
        let documents = try context.fetch(FetchDescriptor<Proposal>())
        let visitIDs = visits.map(\.id)
        let documentIDs = documents.map(\.id)
        #expect(clients.isEmpty)
        #expect(visitIDs == [pastID])
        #expect(documentIDs == [keptID])
    }

    @Test func deleteEverythingDeletesTheRecordsToo() throws {
        let past = ScheduledVisit(operatorID: "op", clientID: pat.id.uuidString, clientName: pat.name,
                                  clientAddress: pat.address, scheduledDate: Date().addingTimeInterval(-86_400))
        context.insert(past)
        _ = invoice("INV-1001")
        try context.save()

        ClientDeletion.perform(.deleteEverything, on: pat, in: context)

        let visits = try context.fetch(FetchDescriptor<ScheduledVisit>())
        let documents = try context.fetch(FetchDescriptor<Proposal>())
        #expect(visits.isEmpty)
        #expect(documents.isEmpty)
    }

    @Test func markInactiveInsteadKeepsTheClient() throws {
        ClientDeletion.perform(.markInactiveInstead, on: pat, in: context)
        let clients = try context.fetch(FetchDescriptor<Client>())
        #expect(clients.count == 1)
        #expect(!pat.isActive)
    }
}
