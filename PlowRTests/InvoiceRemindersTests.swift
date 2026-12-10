//
//  InvoiceRemindersTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Payment reminders: who's listed and in what order, what one says, and
/// what's kept.
@MainActor
struct InvoiceRemindersTests {
    typealias Harness = ActiveRouteStoreTests.Harness
    private let us = Locale(identifier: "en_US")
    private let day: TimeInterval = 86_400

    @discardableResult
    private func invoice(_ h: Harness, _ number: String, total: Double, dueDaysAgo: Double?,
                         client: Client? = nil, sent: Bool = true, now: Date? = nil) -> Proposal {
        let now = now ?? h.clock
        let invoice = Proposal(operatorID: "op", client: client ?? h.client)
        invoice.invoiceNumber = number
        invoice.invoiceSentAt = sent ? now.addingTimeInterval(-100 * day) : nil
        invoice.invoiceDueDate = dueDaysAgo.map { now.addingTimeInterval(-$0 * day) }
        let item = ProposalLineItem(serviceName: "Clear", zoneLabel: "", quantity: 1, unitType: "flat", unitPrice: total)
        h.context.insert(item)
        h.context.insert(invoice)
        invoice.lineItems = [item]
        return invoice
    }

    private func client(_ h: Harness, _ name: String, phone: String = "555-0100", email: String = "") -> Client {
        let client = Client(name: name, phone: phone, address: "", operatorID: "op")
        client.email = email
        h.context.insert(client)
        return client
    }

    private func rows(_ h: Harness) throws -> [InvoiceReminders.Row] {
        InvoiceReminders.rows(try h.context.fetch(FetchDescriptor<Proposal>()),
                              clients: try h.context.fetch(FetchDescriptor<Client>()),
                              sent: try h.context.fetch(FetchDescriptor<SentText>()),
                              operatorID: "op", now: h.clock)
    }

    private func method(_ h: Harness, _ value: String, order: Int = 0, active: Bool = true,
                        operatorID: String = "op") -> PaymentMethod {
        let method = PaymentMethod(operatorID: operatorID, label: "Venmo", value: value, methodType: "link", sortOrder: order)
        method.isActive = active
        h.context.insert(method)
        return method
    }

    private func draft(_ h: Harness, _ invoices: [Proposal], _ channel: InvoiceReminders.Channel = .text,
                       methods: [PaymentMethod] = [], profiles: [BusinessProfile] = []) -> InvoiceReminders.Draft? {
        InvoiceReminders.draft(channel, to: h.client, about: invoices, profiles: profiles, methods: methods, locale: us)
    }

    // MARK: - Who

    @Test func onlyOverdueInvoicesAreListedAtTheirBalance() throws {
        let h = try Harness(stopCount: 0)
        let partly = invoice(h, "INV-1", total: 100, dueDaysAgo: 45)
        Payments.record(40, method: "", receivedAt: h.clock, on: partly, in: h.context, now: h.clock)
        invoice(h, "INV-2", total: 50, dueDaysAgo: 5)
        invoice(h, "INV-3", total: 999, dueDaysAgo: -3)                           // not due yet
        invoice(h, "INV-4", total: 999, dueDaysAgo: 0)                            // due today
        invoice(h, "INV-5", total: 999, dueDaysAgo: 9, sent: false)               // a draft
        invoice(h, "INV-6", total: 999, dueDaysAgo: 9).invoicePaidAt = h.clock
        invoice(h, "INV-7", total: 999, dueDaysAgo: 9).voidedAt = h.clock
        invoice(h, "INV-8", total: 999, dueDaysAgo: 9).operatorID = "someone-else"
        invoice(h, "INV-9", total: 999, dueDaysAgo: -3, client: client(h, "Not Late"))

        let all = try rows(h)
        #expect(all.count == 1)
        let row = try #require(all.first)
        #expect(row.client === h.client)
        #expect(row.invoices.map(\.invoiceNumber) == ["INV-1", "INV-2"])          // the most overdue first
        #expect(row.owed == 110)
        #expect(row.daysLate == 45)
        #expect(row.lastReminded == nil)
    }

    @Test func sampleClientsAreLeftOut() throws {
        let h = try Harness(stopCount: 0)
        let sample = client(h, SampleData.clients[0].name)
        sample.tags = [SampleData.tag]
        try #require(SampleData.isSample(sample))
        invoice(h, "INV-1", total: 10, dueDaysAgo: 5, client: sample)
        #expect(try rows(h).isEmpty)
    }

    // Never reminded, then the longest since, by day; ties go to the latest
    // payer, then the most owed.
    @Test func neverRemindedComeFirstThenTheLongestSince() throws {
        let h = try Harness(stopCount: 0)
        func late(_ name: String, _ days: Double, owing: Double = 10, reminded daysAgo: Double? = nil) {
            let who = client(h, name)
            invoice(h, "INV-\(name)", total: owing, dueDaysAgo: days, client: who)
            if let daysAgo {
                TextLog.record(.invoiceReminder, body: "", to: [who.id], in: h.context,
                               now: h.clock.addingTimeInterval(-daysAgo * day))
            }
        }
        late("Today", 90, reminded: 0)
        late("Last week", 80, reminded: 7)
        late("Last month", 2, reminded: 30)
        late("Last week, later", 85, reminded: 6.999)                            // minutes after, the same day
        late("Never", 3)
        late("Never, later", 12)
        late("Never, owes most", 3, owing: 30)
        late("Never, owes more", 3, owing: 20)
        #expect(try rows(h).map(\.name) == ["Never, later", "Never, owes most", "Never, owes more", "Never", "Last month", "Last week, later", "Last week", "Today"])
    }

    @Test func lastRemindedIsTheNewestOfATextOrAnEmail() throws {
        let h = try Harness(stopCount: 0)
        invoice(h, "INV-1", total: 10, dueDaysAgo: 5)
        func log(_ kind: TextLog.Kind, daysAgo: Double) {
            TextLog.record(kind, body: "", to: [h.client.id], in: h.context, now: h.clock.addingTimeInterval(-daysAgo * day))
        }
        log(.text, daysAgo: 1)                                                    // not a reminder
        #expect(try rows(h).first?.lastReminded == nil)
        log(.invoiceReminder, daysAgo: 9)
        log(.invoiceReminderEmail, daysAgo: 4)
        #expect(try rows(h).first?.lastReminded == h.clock.addingTimeInterval(-4 * day))
        log(.invoiceReminder, daysAgo: 2)
        #expect(try rows(h).first?.lastReminded == h.clock.addingTimeInterval(-2 * day))
        // The newest, whatever order the store hands them over in.
        let byDate = try h.context.fetch(FetchDescriptor<SentText>(sortBy: [SortDescriptor(\.sentAt)]))
        for sent in [byDate, byDate.reversed()] {
            #expect(InvoiceReminders.lastReminded(sent) == [h.client.id.uuidString: h.clock.addingTimeInterval(-2 * day)])
        }
    }

    @Test func theDayOfAReminderIsSaid() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        func on(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
        }
        let now = try on(2026, 12, 10, 9)
        func text(_ date: Date) -> String { InvoiceReminders.remindedText(date, now: now, locale: us, calendar: calendar) }
        #expect(text(try on(2026, 12, 10, 1)) == "Reminded Today")
        #expect(text(try on(2026, 12, 9, 23)) == "Reminded Dec 9")
        #expect(text(try on(2025, 12, 3, 9)) == "Reminded Dec 3, 2025")
    }

    // MARK: - How

    @Test func aButtonNeedsTheDeviceAndTheClientsDetails() throws {
        let h = try Harness(stopCount: 0)
        let both = client(h, "Both", email: "both@example.com")
        let phone = client(h, "Phone")
        let email = client(h, "Email", phone: " ", email: "email@example.com")
        let neither = client(h, "Neither", phone: "")
        func ways(_ client: Client?, text: Bool = true, mail: Bool = true) -> [InvoiceReminders.Channel] {
            InvoiceReminders.channels(for: client, canText: text, canEmail: mail)
        }
        #expect(ways(both) == [.text, .email])
        #expect(ways(both, text: false) == [.email])
        #expect(ways(both, mail: false) == [.text])
        #expect(ways(phone) == [.text])
        #expect(ways(email) == [.email])
        let notAnAddress = client(h, "Import", phone: "", email: "n/a")
        #expect(ways(notAnAddress).isEmpty)
        #expect(InvoiceReminders.missing(for: notAnAddress, canText: true, canEmail: true) == "No phone number or email address")
        #expect(ways(neither).isEmpty && ways(nil).isEmpty && ways(phone, text: false).isEmpty)
        func missing(_ client: Client?) -> String {
            InvoiceReminders.missing(for: client, canText: false, canEmail: false)
        }
        #expect(missing(neither) == "No phone number or email address")
        #expect(missing(phone).hasPrefix("No email address"))
        #expect(missing(email).hasPrefix("No phone number"))
        #expect(missing(nil) == "This client was deleted")
    }

    // MARK: - What it says

    // Word for word what it was before the pay link was added.
    @Test func oneInvoicesReminderIsUnchangedWithNoPayLink() throws {
        let h = try Harness(stopCount: 0)
        h.client.phone = "555-0100"
        let late = invoice(h, "INV-7", total: 149.5, dueDaysAgo: 5, now: .now)
        let due = try #require(late.invoiceDueDate).formatted(.dateTime.month(.abbreviated).day().year().locale(us))
        let was = "Hi Client 0, just a friendly reminder that invoice INV-7 for $149.50 is overdue. Due: \(due). Please reach out if you have any questions — thank you!"
        #expect(draft(h, [late])?.body == was)
        // Only an inactive link, or another business's: still none.
        let off = method(h, "venmo.com/u/off", active: false)
        let other = method(h, "venmo.com/u/other", operatorID: "someone-else")
        #expect(draft(h, [late], methods: [off, other])?.body == was)
        let on = method(h, "venmo.com/u/me", order: 2)
        #expect(draft(h, [late], methods: [off, other, on])?.body == was + "\n\nPay online: https://venmo.com/u/me")
    }

    // Sent, not marked paid, with nothing owed: no link asking to pay it.
    @Test func thereIsNoPayLinkWithNothingToPay() throws {
        let h = try Harness(stopCount: 0)
        h.client.phone = "555-0100"
        let nothing = invoice(h, "INV-1", total: 0, dueDaysAgo: 5)
        let body = try #require(draft(h, [nothing], methods: [method(h, "venmo.com/u/me")])?.body)
        #expect(!body.contains("Pay online"))
    }

    @Test func severalInvoicesAreOneMessageWithOnePayLink() throws {
        let h = try Harness(stopCount: 0)
        h.client.phone = "555-0100"
        let first = invoice(h, "INV-1", total: 100, dueDaysAgo: 45)
        Payments.record(40, method: "", receivedAt: h.clock, on: first, in: h.context, now: h.clock)
        let second = invoice(h, "INV-2", total: 1_250, dueDaysAgo: 5)
        let someoneElses = invoice(h, "INV-3", total: 77, dueDaysAgo: 5, client: client(h, "Bo"))
        func due(_ invoice: Proposal) throws -> String {
            try #require(invoice.invoiceDueDate).formatted(.dateTime.month(.abbreviated).day().year().locale(us))
        }
        let links = [method(h, "venmo.com/u/second", order: 1), method(h, "venmo.com/u/first", order: 0)]
        let body = try #require(draft(h, [first, second, someoneElses], methods: links)?.body)
        #expect(body == """
        Hi Client 0, just a friendly reminder that 2 invoices are overdue, with a total balance of $1,310.00.

        INV-1: $60.00, due \(try due(first))
        INV-2: $1,250.00, due \(try due(second))

        Please reach out if you have any questions — thank you!

        Pay online: https://venmo.com/u/first
        """)
    }

    @Test func anEmailSaysTheSameWithTheBusinessInItsSubject() throws {
        let h = try Harness(stopCount: 0)
        h.client.phone = "555-0100"
        h.client.email = " pat@example.com "
        let late = invoice(h, "INV-1", total: 10, dueDaysAgo: 5)
        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Summit Grounds"
        h.context.insert(profile)
        let email = try #require(draft(h, [late], .email, profiles: [profile]))
        #expect(email.subject == "Payment reminder from Summit Grounds")
        #expect(email.recipient == "pat@example.com")
        #expect(email.body == draft(h, [late])?.body)
        #expect(draft(h, [late], .email)?.subject == "Payment reminder")
        h.client.email = ""
        #expect(draft(h, [late], .email) == nil)
    }

    // MARK: - What's kept

    @Test(arguments: InvoiceReminders.Channel.allCases)
    func onlyASentReminderIsKept(_ channel: InvoiceReminders.Channel) throws {
        let h = try Harness(stopCount: 0)
        h.client.phone = "555-0100"
        h.client.email = "pat@example.com"
        let late = invoice(h, "INV-1", total: 10, dueDaysAgo: 5)
        let draft = try #require(draft(h, [late], channel))
        for result in [ComposerResult.cancelled, .saved, .failed] {
            #expect(!InvoiceReminders.finished(result, draft, in: h.context, now: h.clock))
        }
        #expect(try h.context.fetch(FetchDescriptor<SentText>()).isEmpty)

        #expect(InvoiceReminders.finished(.sent, draft, in: h.context, now: h.clock))
        let kept = try h.context.fetch(FetchDescriptor<SentText>())
        #expect(kept.count == 1)
        #expect(kept.first?.kind == (channel == .text ? "invoiceReminder" : "invoiceReminderEmail"))
        #expect(kept.first?.body == draft.body)
        #expect(try rows(h).first?.lastReminded == h.clock)
        let onTimeline = ClientTimeline.events(for: h.client, now: h.clock, in: h.context).first { $0.kind == .text }
        #expect(onTimeline?.title == (channel == .text ? "Invoice reminder sent" : "Invoice reminder emailed"))
    }
}
