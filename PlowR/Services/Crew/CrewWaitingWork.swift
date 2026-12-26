import Foundation

/// What of the crew's work is on this phone and not in the business's records,
/// as Crew Work shows it: read from `CrewSync`, and nothing here changes it.
struct CrewWaitingWork: Equatable {
    enum Standing: Equatable {
        /// The owner deleted its job, and the helper has changed it since.
        case changedAfterDelete
        /// The owner dismissed it, as it couldn't be read, and the helper has
        /// changed it since.
        case changedAfterDismiss
        /// It says too little to make a job of, and no PlowR will read more in it.
        case unreadable
        /// The same of a later version of one that is a job already.
        case changeUnreadable
        /// Another of the business's devices took it in, and it isn't here.
        case missing
        /// A stop with no client that was passed, or done with nothing
        /// entered: there is nothing to keep, and it is only listed.
        case listed
    }

    /// A report that isn't in the records.
    struct Report: Equatable, Identifiable {
        /// The report's record name.
        var id: String
        var standing: Standing
        /// "" when it isn't known: the report itself isn't on this phone.
        var performer = ""
        var clientName = ""
        /// Whose stop it was, by its receipt, when that is all there is.
        var clientID = ""
        var at: Date?
        var minutes = 0
        /// Of one that can't be read: another device may have an earlier version.
        var mayBeElsewhere = false
        /// Whether Add to Jobs can work.
        var canBeAdded = true
        var outcome = CrewStopReport.Outcome.done
        var reason = ""
    }

    /// Photos of one stop whose report never came.
    struct Photos: Equatable, Identifiable {
        /// Their report's record name.
        var id: String
        var names: [String]
        /// "" when it isn't known.
        var performer = ""
    }

    var reports: [Report] = []
    var photos: [Photos] = []
    /// Records only a newer PlowR can read. Not pictures that can't be read,
    /// which no PlowR will, nor reports (`Standing.unreadable`).
    var unread = 0
    /// Something couldn't be saved here, time after time.
    var isNotSaving = false

    /// Saves that fail in a row before the owner is told.
    static let failuresTold = 3
}

extension CrewSync {
    var waitingWork: CrewWaitingWork {
        guard isAvailable else { return CrewWaitingWork() }
        var waiting = CrewWaitingWork()
        let received = Dictionary(received.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        func report(_ name: String, _ standing: CrewWaitingWork.Standing) -> CrewWaitingWork.Report {
            var made = CrewWaitingWork.Report(id: name, standing: standing, clientID: clientID(ofReceipt: name) ?? "")
            guard let report = received[name].flatMap({ try? CrewStopReport(record: $0) }) else { return made }
            made.performer = performerName(ofReport: report)
            (made.clientName, made.clientID) = (report.clientName.isEmpty ? report.address : report.clientName, report.clientID)
            (made.at, made.minutes) = (report.finishedAt, max(0, report.minutes))
            if standing == .unreadable || standing == .changeUnreadable {
                made.at = report.finishedAt ?? report.leftAt ?? report.startedAt ?? report.arrivedAt ?? origin(of: name)?.savedAt
                made.mayBeElsewhere = mayBeAJobElsewhere(report: name, revision: report.revision)
            }
            (made.outcome, made.reason) = (report.outcome, report.cantServiceReason)
            return made
        }
        let held = heldReports
        let holds = Dictionary(held.map { ($0.name, $0.hold) }, uniquingKeysWith: { first, _ in first })
        // Not while an earlier version is about to be a job: this is then a change to it.
        let broken = unread.filter { one in
            guard one.isBrokenReport, one.isDismissed != true, !mayLackReceipts else { return false }
            guard received[one.name] != nil else { return true }
            return switch holds[one.name] {
            case .unusable, .receivedElsewhere, .changedAfterDelete, .passed, .nothingEntered: true
            default: false
            }
        }
        let brokenNames = Set(broken.map(\.name))
        // One that iCloud has only as it can't be read can't be added.
        let missing = missingReports.filter { !brokenNames.contains($0) || received[$0] != nil }
        waiting.reports = missing.map {
            var made = report($0, .missing)
            made.canBeAdded = !canNotBeAdded(report: $0)
            return made
        } + held.compactMap {
            switch $0.hold {
            case .changedAfterDelete: report($0.name, isDismissed(report: $0.name) ? .changedAfterDismiss : .changedAfterDelete)
            case .unusable: brokenNames.contains($0.name) || mayLackReceipts ? nil
                : report($0.name, hasJob(report: $0.name) ? .changeUnreadable : .unreadable)
            case .passed, .nothingEntered: report($0.name, .listed)
            default: nil
            }
        }
        // Those that didn't read as a report at all: who sent each, and when.
        waiting.reports += broken.map {
            CrewWaitingWork.Report(id: $0.name, standing: hasJob(report: $0.name) ? .changeUnreadable : .unreadable,
                                   performer: $0.origin?.createdBy.flatMap { nameOnShare($0) } ?? "",
                                   clientID: clientID(ofReceipt: $0.name) ?? "", at: $0.origin?.savedAt,
                                   mayBeElsewhere: mayBeAJobElsewhere(report: $0.name, revision: $0.revision))
        }
        let photos = heldPhotos, now = now
        waiting.photos = Dictionary(grouping: photos.filter { $0.hasNoJob(at: now) }, by: \.report).map { report, photos in
            CrewWaitingWork.Photos(id: report, names: photos.map(\.name),
                                   performer: photos.lazy.compactMap { self.name(ofMaker: $0.name) }.first ?? "")
        }.sorted { $0.id < $1.id }
        waiting.unread = unread.count { !$0.reason.isOfPicture && !$0.isBrokenReport }
        waiting.isNotSaving = held.contains { $0.hold == .notSaved && $0.failures >= CrewWaitingWork.failuresTold }
            || photos.contains { $0.hold == .notSaved && $0.failures >= CrewWaitingWork.failuresTold }
        return waiting
    }
}
