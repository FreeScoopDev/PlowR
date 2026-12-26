import Foundation
import SwiftData

/// One reason a helper's work needs the owner, in a sentence, and what they can
/// do about it.
struct CrewLookReason: Equatable, Identifiable {
    enum Kind: Hashable {
        case noClient, twoPeople, becamePass, otherHand, needsPrice, alreadyTicked, changed, changedAfterInvoice, clock
        case changedAfterDelete, changedAfterDismiss, unreadable, changeUnreadable, notHere, photosWithNoJob
        case needsNewerPlowR, notSaving
    }

    enum Action: Hashable {
        case billToo, dontBillThis, billInstead
        case openJob, chooseClient
        case seeChanges, keepMine, add, dismiss
        case billIt, dontBillIt, deleteJob, isRight
        case addToLog, dontAdd
        case savePhotos, deletePhotos
    }

    let kind: Kind
    let text: String
    let actions: [Action]
    var id: Kind { kind }

    /// A button's words. Those that name the helper need theirs.
    static func title(of action: Action, performer: String) -> String {
        switch action {
        case .billToo: "Bill This Job Too"
        case .dontBillThis: "Don't Bill This Job"
        case .billInstead: "Bill This One Instead"
        case .openJob: "Open Job"
        case .chooseClient: "Choose Client"
        case .seeChanges: performer == CrewImportRules.unnamedHelper ? "See the Helper's Changes" : "See \(performer)'s Changes"
        case .keepMine: "Keep Mine"
        case .add: "Add"
        case .dismiss: "Dismiss"
        case .billIt: "Bill It"
        case .dontBillIt: "Don't Bill It"
        case .deleteJob: "Delete Job"
        case .isRight: "It's Right"
        case .addToLog: "Add to Jobs"
        case .dontAdd: "Don't Add"
        case .savePhotos: "Save to Client's Photos"
        case .deletePhotos: "Delete"
        }
    }
}

/// One thing in Needs a Look: a job with every reason it is there for, work
/// that isn't in the records, or a line with nothing to do about it.
struct CrewLook: Identifiable {
    enum Subject {
        case job(ServiceRecord)
        case report(CrewWaitingWork.Report)
        case photos(CrewWaitingWork.Photos)
        case note
    }

    let id: String
    let subject: Subject
    let title: String
    let detail: String
    /// Whose work: what a button names.
    var performer = ""
    let reasons: [CrewLookReason]

    /// Home counts jobs: not reasons, photos, or lines.
    var isJob: Bool {
        switch subject {
        case .job, .report: true
        case .photos, .note: false
        }
    }

    /// The Crew screen's number: whatever has a button.
    var asks: Bool { reasons.contains { !$0.actions.isEmpty } }
}

/// One line of the last 30 days.
struct CrewWorkRow: Identifiable {
    let id: String
    let at: Date
    let title: String
    let detail: String
    /// The job it opens; nil for a stop that was passed, or not kept.
    var job: ServiceRecord?
    /// "1 photo couldn't be read.", where there is no job's page to say it.
    var photosNote: String?
}

/// Crew Work: what helpers did, and what of it the owner has to look at. It
/// says what the records and `CrewSync` say, and each answer goes through what
/// already keeps the rules (`CrewTwoPeople`, `ServiceRecord`'s reviews,
/// `ServiceLog.deleteRecord`), on every copy of the job.
@MainActor
enum CrewWork {
    // MARK: Needs a Look

    /// Everything that needs the owner, the latest work first, then what isn't
    /// about one job.
    static func needsALook(operatorID: String, waiting: CrewWaitingWork, now: Date = .now, in context: ModelContext) -> [CrewLook] {
        let marked = (try? context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate {
            $0.operatorID == operatorID && ($0.crewReportID != "" || $0.crewReviewRaw != "")
        }))) ?? []
        guard !marked.isEmpty || waiting != CrewWaitingWork() else { return [] }
        let facts = Facts(in: context)
        let jobs = ServiceLog.jobs(marked).compactMap { copies -> (at: Date, look: CrewLook)? in
            let reasons = reasons(for: copies, facts: facts, in: context)
            guard !reasons.isEmpty, let job = shown(copies) else { return nil }
            return (job.performedAt, CrewLook(id: "job-\(job.id)", subject: .job(job), title: title(job.clientName, job.propertyAddress),
                                              detail: detail(of: job, now: now), performer: job.performedByName, reasons: reasons))
        }
        return jobs.sorted { $0.at > $1.at }.map(\.look) + waitingLooks(waiting, facts: facts, now: now)
    }

    /// Home's number.
    static func jobCount(_ looks: [CrewLook]) -> Int { looks.count(where: \.isJob) }

    /// What the reasons of many jobs are worked out from, read once.
    struct Facts {
        let clients: [String: String]
        let invoiceIDs: Set<String>
        let contracts: [Contract]
        /// Every client there is has come from iCloud: one not here is gone.
        let clientsAreHere: Bool

        @MainActor
        init(in context: ModelContext, clientsAreHere: Bool? = nil) {
            let all = (try? context.fetch(FetchDescriptor<Client>())) ?? []
            clients = Dictionary(all.map { ($0.id.uuidString, $0.name) }, uniquingKeysWith: { first, _ in first })
            invoiceIDs = ServiceLog.invoiceIDs(in: context)
            contracts = Contracts.all(in: context)
            self.clientsAreHere = clientsAreHere ?? CrewTwoPeople.isAllHere
        }
    }

    /// Of a job's copies the one its row and page show.
    private static func shown(_ copies: [ServiceRecord]) -> ServiceRecord? {
        ServiceLog.oldest(copies.filter { !$0.crewReportID.isEmpty }) ?? ServiceLog.oldest(copies)
    }

    /// Every copy of `record`'s job.
    static func copies(of record: ServiceRecord, in context: ModelContext) -> [ServiceRecord] {
        ServiceLog.jobs(ServiceLog.records(ofClient: record.clientID, in: context)).first { $0.contains { $0.id == record.id } } ?? [record]
    }

    /// Why `record`'s job needs a look, for its page. A business with no crew
    /// has none, and nothing is read for it.
    static func reasons(for record: ServiceRecord, isAvailable: Bool? = nil, in context: ModelContext) -> [CrewLookReason] {
        guard record.hasCrewData, isAvailable ?? CrewFeature.isAvailable else { return [] }
        return reasons(for: copies(of: record, in: context), facts: Facts(in: context), isPage: true, in: context)
    }

    /// `isPage`: for the job's own page, where a client can be chosen for as
    /// long as it has none, dismissed or not.
    static func reasons(for copies: [ServiceRecord], facts: Facts, isPage: Bool = false, in context: ModelContext) -> [CrewLookReason] {
        guard let job = shown(copies) else { return [] }
        let isInvoiced = copies.contains { facts.invoiceIDs.contains($0.invoiceID) }
        // Asked by any copy: the other device's may not have been merged yet.
        func asking(_ reason: CrewReview) -> ServiceRecord? { copies.first { $0.crewReviews.contains(reason) } }
        let hasClient = facts.clients[job.clientID] != nil
        var all: [CrewLookReason] = []

        // It came with none, or theirs has been deleted, which nothing in the
        // records tells apart from one deleted before it came: work that could
        // still be billed is asked about, once.
        if !hasClient, job.clientID.isEmpty || facts.clientsAreHere, !isInvoiced, !job.crewReportID.isEmpty {
            let isAsked = (job.isBillable || job.isOnHold) && !copies.contains(where: \.isKnownToHaveNoClient)
            if isAsked || isPage {
                all.append(.init(kind: .noClient, text: "This stop isn't linked to a client, so the job can't be billed.",
                                 actions: isAsked ? [.chooseClient, .dismiss] : [.chooseClient]))
            }
        }
        if let held = asking(.twoPeople), !isInvoiced {
            let answers = CrewTwoPeople.answers(for: held, in: context)
            all.append(.init(kind: .twoPeople, text: held.holdText(for: .twoPeople),
                             actions: [.billToo, .dontBillThis] + (answers.contains(.billInstead) ? [.billInstead] : [])))
        }
        if let undone = asking(.undone), !isInvoiced {
            all.append(.init(kind: .becamePass, text: undone.holdText(for: .undone), actions: [.billIt, .dontBillIt, .deleteJob]))
        }
        if let other = asking(.otherHand) {
            let text = other.holdText(for: .otherHand)
            all.append(isInvoiced
                ? .init(kind: .otherHand, text: text.replacing(" Check it before you bill it.", with: ""), actions: [.isRight])
                : .init(kind: .otherHand, text: text, actions: [.isRight, .dontBillIt]))
        }
        if hasClient, !isInvoiced, job.isBillable, let main = ServiceLog.oldest(copies) {
            // Priced on one copy is priced (`WorkBilling`). What a contract
            // covers needs none.
            let unpriced = copies.map { copy in
                let charge = ServiceLog.charge(of: copy, contracts: facts.contracts)
                return ServiceLog.billingStatus(of: copy, invoiced: false, charge: charge) == .needsPrice
                    ? charge.count { $0.needsPrice == true } : 0
            }.min() ?? 0
            if unpriced > 0, main.source != .beforeLog {
                all.append(.init(kind: .needsPrice, text: ServiceLog.needsPriceText(unpriced), actions: [.openJob]))
            }
        }
        if let reason = changed(asking(.changed), undone: asking(.undone), isInvoiced: isInvoiced) { all.append(reason) }
        if let doubtful = asking(.clock) {
            all.append(.init(kind: .clock, text: "The clock on \(doubtful.performerNameInside)'s phone may be wrong. "
                + "Check this job's date and time.", actions: [.openJob, .isRight]))
        }
        return all
    }

    /// What the report has and the job doesn't.
    private static func changed(_ job: ServiceRecord?, undone: ServiceRecord?, isInvoiced: Bool) -> CrewLookReason? {
        if let job, let taken = job.takenIn, taken.keepsVisitsLines == true, !taken.notApplied.isEmpty,
           !(isInvoiced && undone != nil), taken.notRemoved == nil, taken.timesNotApplied != true {
            let names = taken.notApplied.map(\.name).formatted(.list(type: .and))
            return .init(kind: .alreadyTicked, text: "\(job.performedByName) also recorded: \(names).",
                         actions: isInvoiced ? [.dismiss] : [.add, .dismiss])
        }
        if isInvoiced, let job = job ?? undone {
            return .init(kind: .changedAfterInvoice, text: "\(job.performedByName) changed this job after it was invoiced. "
                + "The invoice was not changed.", actions: [.seeChanges, .dismiss])
        }
        guard let job else { return nil }
        return .init(kind: .changed, text: "\(job.performedByName) changed this job after you edited it. Your version was kept.",
                     actions: [.seeChanges, .keepMine])
    }

    /// Under what the helper changed: where the owner can use it.
    static func changesNote(isLocked: Bool) -> String {
        "Your job is as you left it. " + (isLocked ? "It's on an invoice, so its services are fixed. To change them, edit the invoice."
            : "To use any of this, change it on the job's page.")
    }

    private static func waitingLooks(_ waiting: CrewWaitingWork, facts: Facts, now: Date) -> [CrewLook] {
        var looks: [CrewLook] = waiting.reports.compactMap { report in
            let reason: CrewLookReason
            let isNamed = !report.performer.isEmpty && report.performer != CrewImportRules.unnamedHelper
            switch report.standing {
            case .listed: return nil
            case .changedAfterDelete:
                let who = report.performer.isEmpty ? CrewImportRules.unnamedHelper : report.performer
                reason = .init(kind: .changedAfterDelete, text: "\(who) changed a job you deleted.", actions: [.addToLog, .dontAdd])
            case .changedAfterDismiss:
                let who = report.performer.isEmpty ? CrewImportRules.unnamedHelper : report.performer
                reason = .init(kind: .changedAfterDismiss, text: "\(who) changed a report you dismissed.", actions: [.addToLog, .dontAdd])
            case .unreadable:
                let who = isNamed ? report.performer : "your helper"
                reason = .init(kind: .unreadable, text: "This report couldn't be read. " + (report.mayBeElsewhere
                    ? "Check Jobs first: an earlier version may be on another of your devices. Then ask \(who) what they did, "
                        + "and add the job if it's missing."
                    : "Ask \(who) what they did, and add the job yourself."), actions: [.dismiss])
            case .changeUnreadable:
                reason = .init(kind: .changeUnreadable, text: "\(isNamed ? report.performer : "Your helper") changed this job, "
                    + "but the change couldn't be read. Your job hasn't changed. "
                    + "Ask \(isNamed ? report.performer : "them") what changed.", actions: [.dismiss])
            case .missing:
                reason = .init(kind: .notHere, text: "This job was received on another of your devices, but it isn't in Jobs.",
                               actions: report.canBeAdded ? [.addToLog, .dontAdd] : [.dontAdd])
            }
            let name = facts.clients[report.clientID] ?? report.clientName
            let detail = [report.performer, report.at.map { moment($0, now: now) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            // An earlier version of the same report may have a row of its own.
            let isBroken = report.standing == .unreadable || report.standing == .changeUnreadable
            return CrewLook(id: "report-\(report.id)" + (isBroken ? "-unreadable" : ""), subject: .report(report), title: name.isEmpty ? "Crew Job" : name,
                            detail: detail, performer: report.performer, reasons: [reason])
        }
        looks += waiting.photos.map { photos in
            let who = photos.performer.isEmpty ? "a helper" : photos.performer, count = photos.names.count
            let text = "\(count == 1 ? "1 photo" : "\(count) photos") from \(who) arrived without a job."
            return CrewLook(id: "photos-\(photos.id)", subject: .photos(photos), title: "", detail: "", performer: photos.performer,
                            reasons: [.init(kind: .photosWithNoJob, text: text, actions: [.savePhotos, .deletePhotos])])
        }
        func note(_ kind: CrewLookReason.Kind, _ text: String) {
            looks.append(CrewLook(id: "note-\(kind)", subject: .note, title: "", detail: "", reasons: [.init(kind: kind, text: text, actions: [])]))
        }
        if waiting.unread > 0 {
            note(.needsNewerPlowR, waiting.unread == 1 ? "1 item from your crew needs a newer PlowR. Update PlowR to see it."
                : "\(waiting.unread) items from your crew need a newer PlowR. Update PlowR to see them.")
        }
        if waiting.isNotSaving {
            note(.notSaving, "Some crew work couldn't be saved on this device. Check that it has free space. PlowR keeps trying.")
        }
        return looks
    }

    // MARK: The last 30 days

    static let daysShown = 30

    /// Whether the business has any helper's work, or had.
    static func hasAny(operatorID: String, in context: ModelContext) -> Bool {
        let jobs = FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.operatorID == operatorID && $0.crewReportID != "" })
        let checks = FetchDescriptor<TriggerCheck>(predicate: #Predicate { $0.operatorID == operatorID && $0.performedByName != "" })
        let missed = FetchDescriptor<MissedStop>(predicate: #Predicate { $0.operatorID == operatorID })
        return ((try? context.fetchCount(jobs)) ?? 0) > 0 || ((try? context.fetchCount(checks)) ?? 0) > 0
            || ((try? context.fetchCount(missed)) ?? 0) > 0
    }

    /// What helpers did in the last 30 days, by day, the newest first.
    static func days(operatorID: String, waiting: CrewWaitingWork, unreadable: (String) -> Int = { _ in 0 }, now: Date = .now,
                     calendar: Calendar = .current, in context: ModelContext) -> [(day: Date, rows: [CrewWorkRow])] {
        let from = calendar.date(byAdding: .day, value: 1 - daysShown, to: calendar.startOfDay(for: now)) ?? now
        let jobs = (try? context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate {
            $0.operatorID == operatorID && $0.crewReportID != "" && $0.performedAt >= from
        }))) ?? []
        let checks = (try? context.fetch(FetchDescriptor<TriggerCheck>(predicate: #Predicate {
            $0.operatorID == operatorID && $0.performedByName != "" && $0.sourceRaw == "stop" && $0.checkedAt >= from
        }))) ?? []
        let missed = (try? context.fetch(FetchDescriptor<MissedStop>(predicate: #Predicate {
            $0.operatorID == operatorID && $0.reportedAt >= from
        }))) ?? []
        func note(_ report: String) -> String? {
            let count = unreadable(report)
            return count > 0 ? CrewPhotos.unreadableText(count) : nil
        }
        var rows = ServiceLog.jobs(jobs).compactMap { shown($0) }.map { job in
            CrewWorkRow(id: "job-\(job.id)", at: job.performedAt, title: title(job.clientName, job.propertyAddress),
                        detail: line(job.performedByName, job.performedAt, doneText(minutes: Int(job.minutes.rounded()))), job: job)
        }
        rows += checks.map {
            CrewWorkRow(id: "check-\($0.id)", at: $0.checkedAt, title: title($0.clientName, ""),
                        detail: line($0.performedByName, $0.checkedAt, passText(.belowTrigger, "")),
                        photosNote: note(CrewPass.check($0).reportName))
        }
        rows += missed.map {
            CrewWorkRow(id: "missed-\($0.id)", at: $0.reportedAt, title: title($0.clientName, $0.address),
                        detail: line($0.performedByName, $0.reportedAt, passText(.cantService, $0.reason)),
                        photosNote: note(CrewPass.missed($0).reportName))
        }
        rows += waiting.reports.compactMap { report in
            guard report.standing == .listed, let at = report.at, at >= from else { return nil }
            let what = report.outcome == .done ? "Done, nothing recorded" : passText(report.outcome, report.reason)
            return CrewWorkRow(id: "report-\(report.id)", at: at, title: title(report.clientName, ""), detail: line(report.performer, at, what),
                               photosNote: note(report.id))
        }
        return Dictionary(grouping: rows) { calendar.startOfDay(for: $0.at) }
            .map { (day: $0.key, rows: $0.value.sorted { ($0.at, $0.id) > ($1.at, $1.id) }) }
            .sorted { $0.day > $1.day }
    }

    // MARK: Words

    private static func title(_ name: String, _ address: String) -> String {
        [name, address].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "Stop with No Name"
    }

    /// "Mike · 7:42 AM · Done · 12 min"
    private static func line(_ who: String, _ at: Date, _ what: String) -> String {
        [who.isEmpty ? CrewImportRules.unnamedHelper : who, at.formatted(date: .omitted, time: .shortened), what].joined(separator: " · ")
    }

    private static func doneText(minutes: Int) -> String { minutes >= 1 ? "Done · \(minutes) min" : "Done" }

    private static func passText(_ outcome: CrewStopReport.Outcome, _ reason: String) -> String {
        guard outcome == .cantService else { return "Below trigger" }
        return reason.isEmpty ? "Couldn't service" : "Couldn't service: \(reason)"
    }

    /// "Mike · Dec 22, 7:42 AM": in Needs a Look, which isn't by day.
    private static func detail(of job: ServiceRecord, now: Date) -> String {
        [job.performedByName, moment(job.performedAt, now: now)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func moment(_ date: Date, now: Date) -> String {
        "\(WorkBilling.day(date, now: now)), \(date.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: The owner's answers

    static let notSavedLine = "Your answer wasn't saved, and nothing was changed."

    /// Does what `action` says for `reason` on every copy of `record`'s job,
    /// and saves. Nothing is changed if it can't be saved, nor if the answer
    /// can't be given any more (the job was invoiced meanwhile). Not of the
    /// actions a screen has to ask more for, or that open something.
    static func answer(_ action: CrewLookReason.Action, to reason: CrewLookReason.Kind, on record: ServiceRecord, in context: ModelContext,
                       save: (ModelContext) throws -> Void = { try $0.save() }) -> SaveOrAlert.Failure? {
        let copies = copies(of: record, in: context)
        guard reasons(for: copies, facts: Facts(in: context), in: context).contains(where: { $0.kind == reason && $0.actions.contains(action) })
        else { return nil }
        switch (action, reason) {
        case (.billToo, _): CrewTwoPeople.answer(.billToo, for: record, in: context)
        case (.dontBillThis, _): CrewTwoPeople.answer(.dontBill, for: record, in: context)
        case (.billInstead, _): CrewTwoPeople.answer(.billInstead, for: record, in: context)
        case (.billIt, _):
            copies.forEach { $0.answerToBill(.undone) }
            ServiceLog.takeVisitAfterPass(for: copies, in: context)
        case (.dontBillIt, _): copies.forEach { $0.answerAll(bill: false) }
        case (.deleteJob, _): copies.forEach { ServiceLog.deleteRecord($0, in: context) }
        case (.isRight, .clock): copies.forEach { $0.dismiss(.clock) }
        case (.isRight, _): copies.forEach { $0.confirm(.otherHand) }
        case (.add, _):
            for copy in copies {
                let missing = CrewImportRules.missing(copy.takenIn?.notApplied ?? [], from: copy.lines)
                if !missing.isEmpty { copy.lines += missing }
                copy.dismiss(.changed)
            }
        case (.dismiss, .noClient): copies.forEach { $0.needsNoClient() }
        case (.dismiss, .changedAfterInvoice):
            // Also that the stop was passed, which the invoice doesn't follow.
            copies.forEach { $0.confirm(.undone) }
            copies.forEach { $0.dismiss(.changed) }
        case (.dismiss, _), (.keepMine, _): copies.forEach { $0.dismiss(.changed) }
        case (.openJob, _), (.chooseClient, _), (.seeChanges, _), (.addToLog, _), (.dontAdd, _), (.savePhotos, _), (.deletePhotos, _):
            return nil
        }
        return SaveOrAlert.attempt(line: notSavedLine, save: { try save(context) }, undo: { context.rollback() })
    }

    /// Where Choose Client puts a job of `client`'s with nothing more to ask;
    /// nil when they have several places.
    static func onlyPlace(of client: Client) -> Place? {
        let places = Place.all(of: client)
        return places.count == 1 ? places[0] : nil
    }

    /// Choose Client: the job, on every copy, is `client`'s at `place`, with
    /// what couldn't be priced without knowing where priced as an import does
    /// it (`CrewImportRules.lines`), its photos theirs too, and counted in
    /// their totals. It is the work of their visit there that day
    /// (`ServiceLog.takeVisit`), and on the invoice already made for that,
    /// unless the helper has since passed the stop: then only once it is to
    /// be billed after all. It is billed like any other from then on: held if
    /// someone else did the place that day, and no charge if they are comped.
    static func chooseClient(_ client: Client, at place: Place, for record: ServiceRecord, in context: ModelContext,
                             locale: Locale = .current,
                             save: (ModelContext) throws -> Void = { try $0.save() }) -> SaveOrAlert.Failure? {
        let copies = copies(of: record, in: context), clientID = client.id.uuidString
        let catalog = ((try? context.fetch(FetchDescriptor<ServiceItem>())) ?? []).filter { $0.operatorID == record.operatorID }
        let items = Dictionary(catalog.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        func priced(_ line: ServiceRecord.Line) -> ServiceRecord.Line {
            guard line.needsPrice == true, let item = items[line.serviceID],
                  let price = InvoiceLines.recordedPrice(unitType: item.unitType, pricePerUnit: item.pricePerUnit, zones: place.zones,
                                                         amount: DecimalText.number(line.quantity, locale: locale)) else { return line }
            var line = line
            (line.price, line.needsPrice) = (price, nil)
            return line
        }
        for copy in copies {
            (copy.clientID, copy.clientName, copy.propertyID) = (clientID, client.name, place.id)
            if !place.address.isEmpty { copy.propertyAddress = place.address }
            let lines = copy.lines.map(priced)
            if lines != copy.lines { copy.lines = lines }
            // At the same price, or what the helper changes next would be taken
            // for something the owner had set.
            if var taken = copy.takenIn {
                (taken.lines, taken.notApplied) = (taken.lines.map(priced), taken.notApplied.map(priced))
                if taken != copy.takenIn { copy.takenIn = taken }
            }
            if client.isComped { copy.answerAll(bill: false) }
            for photo in ServiceLog.photos(of: copy, in: context) { photo.clientID = clientID }
        }
        ServiceLog.takeVisit(for: copies, in: context)
        if !CrewImportRules.isCounted(finishedAt: record.performedAt, lastServiceDate: client.lastServiceDate) {
            client.totalVisits += 1
            client.totalServiceMinutes += record.minutes
            client.lastServiceDate = max(client.lastServiceDate ?? .distantPast, record.performedAt)
        }
        return SaveOrAlert.attempt(line: "The client wasn't saved, and nothing was changed.", save: {
            try CrewTwoPeople.settle(clientID: clientID, isAllHere: CrewTwoPeople.isAllHere, in: context)
            try save(context)
        }, undo: { context.rollback() })
    }
}
