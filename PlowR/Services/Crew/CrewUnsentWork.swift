import Foundation

// Jobs recorded on this phone that can't be sent as who it is now: the crew
// ended first, or another Apple Account recorded them. They stay, and are
// asked about at each launch, until sent, or deleted by the person holding
// the phone. No price, and never whose name: who recorded a job while iCloud
// hadn't said who was signed in isn't known.

/// What a crew's jobs are told by once its copy has gone, in
/// `crew-names.json`: the reports have services and runs by ID.
nonisolated struct CrewWorkNames: Codable, Equatable {
    struct Service: Codable, Equatable {
        var name: String
        var unit: String?
    }

    var zone: CrewZoneIdentity
    var companyName = ""
    var services: [String: Service] = [:]
    /// Route names, by run ID.
    var routes: [String: String] = [:]
    /// It ended because the Apple Account changed.
    var isOtherAccount = false
    /// Who came off the crew, by the ID on their work; none: not known.
    var memberID: String?
}

nonisolated extension CrewHelperFiles {
    static let namesName = "crew-names.json"
    var namesFile: URL { root.appending(path: Self.namesName) }

    /// The same file from before the Apple Account changed, on a phone with no
    /// room to say so in it: whose the jobs are isn't known (`forgetWhoseWork`).
    private var namesSetAsideFile: URL { root.appending(path: "crew-names-other-account.json") }
    var areNamesSetAside: Bool {
        !fileManager.fileExists(atPath: namesFile.path) && fileManager.fileExists(atPath: namesSetAsideFile.path)
    }

    func readNames() -> [CrewWorkNames] {
        let isSetAside = areNamesSetAside, file = isSetAside ? namesSetAsideFile : namesFile
        guard fileManager.fileExists(atPath: file.path), let data = try? readData(file) else { return [] }
        let names = (try? JSONDecoder().decode([CrewWorkNames].self, from: data)) ?? []
        return isSetAside ? names.ofNobodyKnown : names
    }

    func save(_ names: [CrewWorkNames]) throws {
        if names.isEmpty {
            try removeIfPresent(namesFile)
        } else {
            try prepare()
            try writeWork(JSONEncoder().encode(names), namesFile)
        }
        // It says what theirs did, and more.
        try removeIfPresent(namesSetAsideFile)
    }

    /// The Apple Account changed: nobody here may be told that the jobs are
    /// theirs, in a PlowR opened again either. With no room to write that down,
    /// the file gets a name that says it, which needs none, as a membership does
    /// (`saveMark`). Called again, it is written once there is room.
    func forgetWhoseWork() throws {
        let names = readNames()
        guard areNamesSetAside || names.contains(where: { $0.memberID != nil }) else { return }
        do { try save(names.ofNobodyKnown) } catch {
            guard !areNamesSetAside else { return }
            try removeIfPresent(namesSetAsideFile)
            try fileManager.moveItem(at: namesFile, to: namesSetAsideFile)
        }
    }

    /// Adds what is known of a crew now. What was known before and isn't any
    /// more (its catalog has gone) stays.
    func keep(_ names: CrewWorkNames) throws { try save(readNames().adding(names)) }
}

nonisolated extension [CrewWorkNames] {
    /// Without who came off each crew.
    var ofNobodyKnown: [CrewWorkNames] {
        map { crew in
            var crew = crew
            crew.memberID = nil
            return crew
        }
    }

    /// With `names`, and what was known before of the same crew.
    func adding(_ names: CrewWorkNames) -> [CrewWorkNames] {
        var all = self
        var one = names
        if let index = all.firstIndex(where: { $0.zone == names.zone }) {
            let before = all.remove(at: index)
            if one.companyName.isEmpty { one.companyName = before.companyName }
            one.services.merge(before.services) { now, _ in now }
            one.routes.merge(before.routes) { now, _ in now }
        }
        all.append(one)
        return all
    }
}

/// The work of one crew that is "Not sent", by who recorded it.
struct CrewUnsentWork: Identifiable, Equatable {
    enum Whose: String, CaseIterable {
        /// Recorded by who came off the crew.
        case theirs
        /// That may be so, or not.
        case unknown
        /// Recorded with another Apple Account.
        case another
    }

    let zone: CrewZoneIdentity
    let companyName: String
    let whose: Whose
    /// The jobs iCloud doesn't have as they stand, and the sent ones of
    /// `photos`, by record name.
    let reports: [String]
    /// Jobs iCloud never had.
    let jobs: Int
    /// The clients of the jobs it has whose last change it hasn't.
    var changes: [String] = []
    /// Photos that could still go, of jobs that were sent.
    var photos: [CrewLostWork.Stop] = []
    /// A photo of any of `reports` may be in iCloud: nothing may say that all
    /// of it was never sent.
    var mayBePartlySent = false

    var id: String { "\(zone.name)/\(zone.ownerName)/\(whose.rawValue)" }
    var isOtherAccount: Bool { whose == .another }
    var photoCount: Int { photos.map(\.photos).reduce(0, +) }
    /// How many things there are to send.
    var count: Int { jobs + changes.count + photoCount }

    static func groups(_ all: [CrewOutboxEntry], membership: CrewMembership?, names: [CrewWorkNames]) -> [CrewUnsentWork] {
        var zones: [CrewZoneIdentity] = []
        for entry in all where !zones.contains(entry.zone) { zones.append(entry.zone) }
        return zones.flatMap { zone -> [CrewUnsentWork] in
            let known = names.first { $0.zone == zone }
            let company = membership?.zone == zone ? membership?.companyName : known?.companyName
            return Whose.allCases.compactMap { whose in
                let work = all.filter { $0.zone == zone && Self.whose($0, on: membership, names: known) == whose }
                let jobs = jobs(among: work), changes = changes(among: work), photos = photos(among: work, all: all)
                guard !jobs.isEmpty || !changes.isEmpty || !photos.isEmpty else { return nil }
                let reports = jobs + changes.map(\.recordName) + photos.map(\.report)
                return CrewUnsentWork(zone: zone, companyName: company ?? "", whose: whose, reports: reports,
                                      jobs: jobs.count, changes: changes.map(\.clientName), photos: photos.map(\.stop),
                                      mayBePartlySent: all.contains {
                                          !$0.isConfirmed && $0.mayBeSent && reports.contains($0.photo?.reportID ?? "")
                                      })
            }
        }
    }

    /// Who recorded `entry`, of the crew `names` tells of; nil: it waits.
    static func whose(_ entry: CrewOutboxEntry, on membership: CrewMembership?, names: CrewWorkNames?) -> Whose? {
        if membership?.zone == entry.zone { return isWaiting(entry, on: membership) ? nil : .another }
        if names?.isOtherAccount == true { return .another }
        guard let member = names?.memberID, !member.isEmpty else { return .unknown }
        return member == entry.memberID ? .theirs : .another
    }

    /// Made for the crew this phone is on, by who it is now, or by somebody
    /// not known yet.
    static func isWaiting(_ entry: CrewOutboxEntry, on membership: CrewMembership?) -> Bool {
        guard let membership, membership.zone == entry.zone else { return false }
        return membership.memberID.isEmpty || membership.memberID == entry.memberID
    }

    /// The jobs in `work` that iCloud never had.
    static func jobs(among work: [CrewOutboxEntry]) -> [String] {
        work.filter { $0.report != nil && !$0.isConfirmed && !$0.isUnsentChange }.map(\.name)
    }

    /// Those it has, changed here since.
    static func changes(among work: [CrewOutboxEntry]) -> [CrewStopReport] {
        work.filter(\.isUnsentChange).compactMap(\.report)
    }

    /// The photos still to go of the jobs in `work` that it has.
    static func photos(among work: [CrewOutboxEntry], all: [CrewOutboxEntry]) -> [(report: String, stop: CrewLostWork.Stop)] {
        let waiting = all.filter { !$0.isConfirmed && !$0.isGivenUp && $0.photo != nil }
        return work.filter { $0.isConfirmed || $0.isUnsentChange }.compactMap(\.report).flatMap { report in
            CrewLostWork.Stop.photos(waiting.filter { $0.photo?.reportID == report.recordName }, of: report).map { (report.recordName, $0) }
        }
    }
}

/// What Leave and each delete say of work on this phone.
struct CrewWorkAtRisk: Equatable {
    /// By crew, and by who recorded them: jobs the business doesn't have.
    struct Jobs: Equatable {
        var companyName: String
        var count: Int
        /// Changes to jobs it has.
        var changes = 0
        var whose = CrewUnsentWork.Whose.theirs
    }

    /// Photos not sent, of jobs that were.
    struct Photos: Equatable {
        var companyName: String
        var stops: [CrewLostWork.Stop]
    }

    var jobs: [Jobs] = []
    var photos: [Photos] = []
    /// Entered in Record Job on a run still going, or saved.
    var entered: [CrewLostWork.Stop] = []

    /// One more job, said with the others of that crew and person.
    mutating func addJob(companyName: String, whose: CrewUnsentWork.Whose) {
        if let index = jobs.firstIndex(where: { $0.companyName == companyName && $0.whose == whose }) {
            jobs[index].count += 1
        } else {
            jobs.append(.init(companyName: companyName, count: 1, whose: whose))
        }
    }

    /// One sentence each, for a screen that deletes them.
    var deleteLines: [String] {
        var lines = jobs.map { jobs in
            let how = switch jobs.whose {
            case .theirs: "you recorded"
            case .unknown: "recorded on this phone"
            case .another: "recorded earlier on this phone"
            }
            let isOne = jobs.count + jobs.changes == 1
            return "\(CrewUnsentCopy.what(jobs: jobs.count, changes: jobs.changes, photos: 0)) \(how) \(isOne ? "hasn't" : "haven't") reached "
                + "\(CrewCompany.name(jobs.companyName)). Deleting removes \(isOne ? "it" : "them") for good."
        }
        for crew in photos {
            lines += CrewRunCopy.eachPhotosAt(crew.stops) { text, count, mayBeSent in
                "\(text) \(mayBeSent ? "may not have" : count == 1 ? "hasn't" : "haven't") reached \(CrewCompany.name(crew.companyName)). "
                    + "Deleting removes \(count == 1 ? "it" : "them") for good."
            }
        }
        if let entered = CrewRunCopy.lostText(entered) { lines.append(entered) }
        return lines
    }
}

/// What Leave Crew asks about: what waits, once sending was tried.
struct CrewLeftBehind: Equatable {
    /// They stay on the phone, not sent.
    var jobs = 0
    /// Changes to jobs that were sent: they stay too.
    var changes = 0
    /// Of jobs that were sent: they go.
    var photos: [CrewLostWork.Stop] = []

    var photoCount: Int { photos.map(\.photos).reduce(0, +) }
}

// MARK: - Share a Summary

/// The jobs as plain text, and their pictures, for the share sheet.
struct CrewWorkSummary: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let pictures: [URL]

    static func == (one: CrewWorkSummary, two: CrewWorkSummary) -> Bool { one.text == two.text && one.pictures == two.pictures }

    /// One block per job, first done first. Nobody's name but the client's.
    /// `areServicesUnread`: `names` is without the crew's list, which couldn't
    /// be read, so a service missing there may still be on it.
    init(_ work: CrewUnsentWork, among all: [CrewOutboxEntry], names: CrewWorkNames?, areServicesUnread: Bool = false,
         files: CrewHelperFiles) {
        let wanted = Set(work.reports)
        let runs = Dictionary(all.compactMap(\.run).map { ($0.runID, $0.routeName) }, uniquingKeysWith: { first, _ in first })
        var pictures: [URL] = []
        let reports = all.filter { wanted.contains($0.name) }.compactMap(\.report)
            .sorted { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }
        let sent = Set(all.filter { $0.isConfirmed || $0.isUnsentChange }.map(\.name))
        let changed = Set(all.filter(\.isUnsentChange).map(\.name))
        let blocks = reports.map { report -> String in
            let isSent = sent.contains(report.recordName)
            // Of a job that was sent, those that weren't.
            let entries = all.filter { (!isSent || !$0.isConfirmed) && $0.photo?.reportID == report.recordName }
            let photos = entries.compactMap(\.photo), unsure = entries.filter(\.mayBeSent).count
            let there = photos.map { files.pictureFile(photoID: $0.photoID) }
                .filter { files.fileManager.fileExists(atPath: $0.path) }
            // One iCloud has may have been tidied away.
            let missing = all.filter { $0.photo?.reportID == report.recordName && $0.pictureIsGone && !$0.isConfirmed }.count
            pictures += there
            let route = runs[report.runID] ?? names?.routes[report.runID] ?? ""
            let day = report.finishedAt?.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().hour().minute()) ?? ""
            let services = report.completedServiceIDs.map { id -> String in
                let service = names?.services[id]
                let name = service?.name ?? (areServicesUnread ? "A service PlowR couldn't read" : "A service no longer on the list")
                guard let count = report.quantitiesByService[id] else { return name }
                return "\(name): \([count, service?.unit].compactMap { $0 }.joined(separator: " "))"
            }
            return [[route, day].filter { !$0.isEmpty }.joined(separator: " · "),
                    [report.clientName, report.address].filter { !$0.isEmpty }.joined(separator: ", "),
                    CrewStopResult(report).text,
                    services.isEmpty ? "" : "Services: \(services.joined(separator: ", "))",
                    report.customItemNames.isEmpty ? "" : "Also: \(report.customItemNames.joined(separator: ", "))",
                    report.notes.isEmpty ? "" : "Notes: \(report.notes)",
                    isSent ? CrewUnsentCopy.sentWithout(photos.count - unsure, unsure: unsure, change: changed.contains(report.recordName)) : there.isEmpty ? "" : CrewRunCopy.photos(there.count),
                    missing == 0 ? "" : "\(CrewRunCopy.photos(missing)) no longer on this phone"]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        text = blocks.joined(separator: "\n\n")
        self.pictures = pictures
    }
}

// MARK: - Words

enum CrewUnsentCopy {
    static let share = "Share a Summary"
    static let deleteThem = "Delete Them"
    static let later = "Later"
    static let delete = "Delete"
    static let deleteText = "They were never sent. This can't be undone."
    static let deleteTextUnsure = "They may not have been sent. This can't be undone."
    static let trySending = "Try Sending Again"
    static let leaveAnyway = "Leave Anyway"
    static let endRouteFirst = "End your route first."

    private static func them(_ count: Int) -> String { count == 1 ? "it" : "them" }

    /// "2 jobs", "1 photo", or "2 jobs, 1 job change, and 1 photo".
    static func what(jobs: Int, changes: Int = 0, photos: Int) -> String {
        OneTapServices.englishList([jobs == 0 ? nil : CrewRunCopy.jobs(jobs), changes == 0 ? nil : changes == 1 ? "1 job change" : "\(changes) job changes",
                                    photos == 0 ? nil : CrewRunCopy.photos(photos)].compactMap { $0 })
    }

    private static func what(_ work: CrewUnsentWork) -> String { what(jobs: work.jobs, changes: work.changes.count, photos: work.photoCount) }

    static func title(_ work: CrewUnsentWork) -> String {
        guard work.isOtherAccount else {
            let how = work.photos.contains(where: \.mayBeSent) ? "may not have reached" : "didn't reach"
            return "\(what(work)) \(how) \(CrewCompany.name(work.companyName))"
        }
        let how = work.jobs + work.changes.count == 0 ? "added" : "recorded"
        return "\(what(work)) \(how) earlier \(work.count == 1 ? "is" : "are") still on this phone"
    }

    /// Photos alone, some of which may have been sent.
    private static func isUnsure(_ jobs: Int, _ photos: [CrewLostWork.Stop]) -> Bool {
        jobs == 0 && photos.contains(where: \.mayBeSent)
    }

    /// Of jobs the business has.
    private static func changesText(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let list = OneTapServices.englishList(names)
        return names.count == 1 ? "The last change to the job at \(list) hasn't been sent, but the job was."
            : "The last changes to the jobs at \(list) haven't been sent, but the jobs were."
    }

    static func text(_ work: CrewUnsentWork) -> String {
        let (company, them) = (CrewCompany.name(work.companyName), them(work.count))
        // The business has their jobs.
        let photos = CrewRunCopy.eachPhotosAt(work.photos) { text, count, mayBeSent in
            let jobs = Set(work.photos.filter { $0.mayBeSent == mayBeSent }.map(\.id)).count
            return "\(text) \(mayBeSent ? "may not have" : count == 1 ? "hasn't" : "haven't") been sent, but \(jobs == 1 ? "the job was" : "the jobs were")."
        }
        let sent = ([changesText(work.changes)].compactMap { $0 } + photos).map { $0 + " " }.joined()
        if work.isOtherAccount {
            return sent + "To send \(them), sign in to iCloud with the account that joined \(company)'s crew, then open \(company)'s invite link again, or ask for a new one. "
                + "Or share a summary, or delete \(them)."
        }
        return sent + "\(work.whose == .theirs ? "You" : "This phone") came off the crew before \(work.count == 1 ? "it" : "they") could be sent. "
            + "\(work.count == 1 ? "It's" : "They're") still on this phone. You can share a summary with \(company), or delete \(them)."
    }

    /// In a summary, of a job the business has: `photos` certainly weren't; `unsure` may have been.
    static func sentWithout(_ photos: Int, unsure: Int = 0, change: Bool = false) -> String {
        let not = [change ? "its last change" : nil, photos == 0 ? nil : CrewRunCopy.photos(photos)].compactMap { $0 }
        let sent = "This job was sent" + (not.isEmpty ? "" : ", but not " + not.joined(separator: " or "))
        return unsure == 0 ? sent : "\(sent). \(CrewRunCopy.photos(unsure)) may not have been."
    }

    static func deleteTitle(_ work: CrewUnsentWork) -> String { "Delete \(what(work))?" }
    static func deleteText(_ work: CrewUnsentWork) -> String {
        if work.mayBePartlySent || work.photos.contains(where: \.mayBeSent) {
            return work.count == 1 ? "It may not have been sent. This can't be undone." : deleteTextUnsure
        }
        return work.count == 1 ? "It was never sent. This can't be undone." : deleteText
    }

    static func sendingFromBefore(jobs: Int, changes: Int = 0, photos: Int = 0, company: String?) -> String {
        "\(what(jobs: jobs, changes: changes, photos: photos)) from before \(jobs + changes + photos == 1 ? "is" : "are") being sent to \(CrewCompany.name(company))."
    }

    static func leaveTitle(_ left: CrewLeftBehind, company: String?) -> String {
        let staying = left.jobs + left.changes
        let count = staying == 0 ? left.photoCount : staying
        let how = isUnsure(staying, left.photos) ? "may not have" : count == 1 ? "hasn't" : "haven't"
        return "\(what(jobs: left.jobs, changes: left.changes, photos: staying == 0 ? count : 0)) \(how) reached \(CrewCompany.name(company))"
    }

    static func leaveText(_ left: CrewLeftBehind) -> String {
        let photos = CrewRunCopy.eachPhotosAt(left.photos) { text, count, mayBeSent in
            "\(text) \(mayBeSent ? "may not have" : count == 1 ? "hasn't" : "haven't") been sent. "
                + "If you leave now \(count == 1 ? "it's" : "they're") removed from this phone."
        }
        let staying = left.jobs + left.changes
        return ((staying == 0 ? [] : [leaveText(staying)]) + photos).joined(separator: " ")
    }

    private static func leaveText(_ count: Int) -> String {
        "If you leave now \(count == 1 ? "it stays" : "they stay") on this phone, not sent. "
            + "You can share a summary after, or come back with your invite link to send \(them(count))."
    }

    static func waitingRow(jobs: Int, changes: Int = 0, photos: Int = 0, company: String?) -> String {
        "\(what(jobs: jobs, changes: changes, photos: photos)) for \(CrewCompany.name(company)) \(jobs + changes + photos == 1 ? "is" : "are") waiting to send."
    }
}
