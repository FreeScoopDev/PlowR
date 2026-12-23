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
}

nonisolated extension CrewHelperFiles {
    static let namesName = "crew-names.json"
    var namesFile: URL { root.appending(path: Self.namesName) }

    func readNames() -> [CrewWorkNames] {
        guard fileManager.fileExists(atPath: namesFile.path), let data = try? readData(namesFile) else { return [] }
        return (try? JSONDecoder().decode([CrewWorkNames].self, from: data)) ?? []
    }

    func save(_ names: [CrewWorkNames]) throws {
        guard !names.isEmpty else { return try removeIfPresent(namesFile) }
        try prepare()
        try writeWork(JSONEncoder().encode(names), namesFile)
    }

    /// Adds what is known of a crew now. What was known before and isn't any
    /// more (its catalog has gone) stays.
    func keep(_ names: CrewWorkNames) throws {
        var all = readNames()
        var one = names
        if let index = all.firstIndex(where: { $0.zone == names.zone }) {
            let before = all.remove(at: index)
            if one.companyName.isEmpty { one.companyName = before.companyName }
            one.services.merge(before.services) { now, _ in now }
            one.routes.merge(before.routes) { now, _ in now }
        }
        all.append(one)
        try save(all)
    }
}

/// The jobs of one crew that are "Not sent".
struct CrewUnsentWork: Identifiable, Equatable {
    let zone: CrewZoneIdentity
    let companyName: String
    /// Recorded with another Apple Account than the one here now.
    let isOtherAccount: Bool
    /// Their reports, by record name. One iCloud has counts while a photo of
    /// it could still go.
    let reports: [String]

    var id: String { "\(zone.name)/\(zone.ownerName)" }
    var jobs: Int { reports.count }

    static func groups(_ all: [CrewOutboxEntry], outbox: CrewOutbox, membership: CrewMembership?,
                       names: [CrewWorkNames]) -> [CrewUnsentWork] {
        var zones: [CrewZoneIdentity] = []
        for entry in all where !zones.contains(entry.zone) { zones.append(entry.zone) }
        return zones.compactMap { zone in
            let isHere = membership?.zone == zone
            let work = all.filter { $0.zone == zone && !isWaiting($0, on: membership) }
            let reports = jobs(among: work, all: all)
            guard !reports.isEmpty else { return nil }
            let known = names.first { $0.zone == zone }
            return CrewUnsentWork(zone: zone, companyName: isHere ? membership?.companyName ?? "" : known?.companyName ?? "",
                                  isOtherAccount: isHere || known?.isOtherAccount == true, reports: reports)
        }
    }

    /// Made for the crew this phone is on, by who it is now, or by somebody
    /// not known yet.
    static func isWaiting(_ entry: CrewOutboxEntry, on membership: CrewMembership?) -> Bool {
        guard let membership, membership.zone == entry.zone else { return false }
        return membership.memberID.isEmpty || membership.memberID == entry.memberID
    }

    /// The jobs in `work` that iCloud doesn't have whole, and could: a report
    /// it hasn't confirmed, or one with a photo still to go.
    static func jobs(among work: [CrewOutboxEntry], all: [CrewOutboxEntry]) -> [String] {
        let withPhotos = Set(all.filter { !$0.isConfirmed && !$0.isGivenUp }.compactMap { $0.photo?.reportID })
        return work.filter { $0.report != nil && (!$0.isConfirmed || withPhotos.contains($0.name)) }.map(\.name)
    }
}

/// What Leave and each delete say of work on this phone.
struct CrewWorkAtRisk: Equatable {
    /// By crew: jobs the business doesn't have.
    struct Jobs: Equatable {
        var companyName: String
        var count: Int
        var isOtherAccount = false
    }

    var jobs: [Jobs] = []
    /// Photos not sent, of jobs that were.
    var photos: [CrewLostWork.Stop] = []
    var photosCompany = ""
    /// Entered in Record Job on a run still going, or saved.
    var entered: [CrewLostWork.Stop] = []

    /// One sentence each, for a screen that deletes them.
    var deleteLines: [String] {
        var lines = jobs.map { jobs in
            let what = jobs.isOtherAccount
                ? "\(CrewRunCopy.jobs(jobs.count)) recorded with another Apple Account" : "\(CrewRunCopy.jobs(jobs.count)) you recorded"
            return "\(what) \(jobs.count == 1 ? "hasn't" : "haven't") reached \(CrewCompany.name(jobs.companyName)). "
                + "Deleting removes \(jobs.count == 1 ? "it" : "them") for good."
        }
        if let photos = CrewRunCopy.photosAt(photos) {
            lines.append("\(photos.text) \(photos.count == 1 ? "hasn't" : "haven't") reached \(CrewCompany.name(photosCompany)). "
                         + "Deleting removes \(photos.count == 1 ? "it" : "them") for good.")
        }
        if let entered = CrewRunCopy.lostText(entered) { lines.append(entered) }
        return lines
    }
}

/// What Leave Crew asks about: what waits, once sending was tried.
struct CrewLeftBehind: Equatable {
    /// They stay on the phone, not sent.
    var jobs = 0
    /// Of jobs that were sent: they go.
    var photos: [CrewLostWork.Stop] = []
}

// MARK: - Share a Summary

/// The jobs as plain text, and their pictures, for the share sheet.
struct CrewWorkSummary: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let pictures: [URL]

    static func == (one: CrewWorkSummary, two: CrewWorkSummary) -> Bool { one.text == two.text && one.pictures == two.pictures }

    /// One block per job, first done first. Nobody's name but the client's.
    init(_ work: CrewUnsentWork, among all: [CrewOutboxEntry], names: CrewWorkNames?, files: CrewHelperFiles) {
        let wanted = Set(work.reports)
        let runs = Dictionary(all.compactMap(\.run).map { ($0.runID, $0.routeName) }, uniquingKeysWith: { first, _ in first })
        var pictures: [URL] = []
        let reports = all.filter { wanted.contains($0.name) }.compactMap(\.report)
            .sorted { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }
        let blocks = reports.map { report -> String in
            let photos = all.compactMap(\.photo).filter { $0.reportID == report.recordName }
            let there = photos.map { files.pictureFile(photoID: $0.photoID) }
                .filter { files.fileManager.fileExists(atPath: $0.path) }
            // One iCloud has may have been tidied away.
            let missing = all.filter { $0.photo?.reportID == report.recordName && $0.pictureIsGone && !$0.isConfirmed }.count
            pictures += there
            let route = runs[report.runID] ?? names?.routes[report.runID] ?? ""
            let day = report.finishedAt?.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().hour().minute()) ?? ""
            let services = report.completedServiceIDs.map { id -> String in
                let service = names?.services[id]
                let name = service?.name ?? "A service no longer on the list"
                guard let count = report.quantitiesByService[id] else { return name }
                return "\(name): \([count, service?.unit].compactMap { $0 }.joined(separator: " "))"
            }
            return [[route, day].filter { !$0.isEmpty }.joined(separator: " · "),
                    [report.clientName, report.address].filter { !$0.isEmpty }.joined(separator: ", "),
                    CrewStopResult(report).text,
                    services.isEmpty ? "" : "Services: \(services.joined(separator: ", "))",
                    report.customItemNames.isEmpty ? "" : "Also: \(report.customItemNames.joined(separator: ", "))",
                    report.notes.isEmpty ? "" : "Notes: \(report.notes)",
                    there.isEmpty ? "" : CrewRunCopy.photos(there.count),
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
    static let trySending = "Try Sending Again"
    static let leaveAnyway = "Leave Anyway"
    static let endRouteFirst = "End your route first."

    private static func them(_ count: Int) -> String { count == 1 ? "it" : "them" }

    static func title(_ work: CrewUnsentWork) -> String {
        guard work.isOtherAccount else { return "\(CrewRunCopy.jobs(work.jobs)) didn't reach \(CrewCompany.name(work.companyName))" }
        return "\(CrewRunCopy.jobs(work.jobs)) \(work.jobs == 1 ? "was" : "were") recorded with another Apple Account"
    }

    static func text(_ work: CrewUnsentWork) -> String {
        let (company, them) = (CrewCompany.name(work.companyName), them(work.jobs))
        if work.isOtherAccount {
            return "Sign in to iCloud with the account that joined \(company)'s crew to send \(them). Or share a summary, or delete \(them)."
        }
        return "You came off the crew before \(work.jobs == 1 ? "it" : "they") could be sent. "
            + "\(work.jobs == 1 ? "It's" : "They're") still on this phone. You can share a summary with \(company), or delete \(them)."
    }

    static func deleteTitle(_ count: Int) -> String { "Delete \(CrewRunCopy.jobs(count))?" }
    static func deleteText(_ count: Int) -> String { count == 1 ? "It was never sent. This can't be undone." : deleteText }

    static func sendingFromBefore(_ count: Int, company: String?) -> String {
        "\(CrewRunCopy.jobs(count)) from before \(count == 1 ? "is" : "are") being sent to \(CrewCompany.name(company))."
    }

    static func leaveTitle(_ left: CrewLeftBehind, company: String?) -> String {
        if left.jobs == 0, let photos = CrewRunCopy.photosAt(left.photos) {
            return "\(CrewRunCopy.photos(photos.count)) \(photos.count == 1 ? "hasn't" : "haven't") reached \(CrewCompany.name(company))"
        }
        return leaveTitle(left.jobs, company: company)
    }

    static func leaveText(_ left: CrewLeftBehind) -> String {
        let photos = CrewRunCopy.photosAt(left.photos).map {
            "\($0.text) \($0.count == 1 ? "hasn't" : "haven't") been sent. "
                + "If you leave now \($0.count == 1 ? "it's" : "they're") removed from this phone."
        }
        return [left.jobs == 0 ? nil : leaveText(left.jobs), photos].compactMap { $0 }.joined(separator: " ")
    }

    private static func leaveTitle(_ count: Int, company: String?) -> String {
        "\(CrewRunCopy.jobs(count)) \(count == 1 ? "hasn't" : "haven't") reached \(CrewCompany.name(company))"
    }

    private static func leaveText(_ count: Int) -> String {
        "If you leave now \(count == 1 ? "it stays" : "they stay") on this phone, not sent. "
            + "You can share a summary after, or come back with your invite link to send \(them(count))."
    }

    static func waitingRow(_ count: Int, company: String?) -> String {
        "\(CrewRunCopy.jobs(count)) for \(CrewCompany.name(company)) \(count == 1 ? "is" : "are") waiting to send."
    }
}
