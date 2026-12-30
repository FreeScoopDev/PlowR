#if DEBUG
import SwiftData
import SwiftUI

/// Settings > Developer, standing in for the helper's screens until they
/// are built: the invite waiting for Join, where the helper's sync stands,
/// what the copy holds, and Leave. Debug builds only.
struct CrewHelperDebugRows: View {
    @State private var answer: String?
    @State private var runAnswer: String?
    @State private var sendAnswer: String?
    @State private var isAskingToLeave = false
    private let sync = CrewHelperSync.shared

    var body: some View {
        LabeledContent("Helper Status", value: Self.text(sync.status))
        if let invite = sync.invite {
            Button {
                Task { answer = Self.text(await sync.join()) }
            } label: {
                Label("Crew Invite Waiting: Join \(invite.companyName ?? "Crew")", systemImage: "person.badge.plus")
            }
        }
        if let answer { LabeledContent("Last Answer", value: answer) }
        if sync.membership != nil {
            LabeledContent("Helper's Copy", value: counts)
            Button {
                Task { await sync.refresh() }
            } label: {
                Label("Read Crew Routes Now", systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) {
                isAskingToLeave = true
            } label: {
                Label("Leave Crew", systemImage: "rectangle.portrait.and.arrow.right")
            }
            .confirmationDialog("Leave this crew?", isPresented: $isAskingToLeave, titleVisibility: .visible) {
                Button("Leave Crew", role: .destructive) {
                    Task { answer = Self.text(await sync.leave()) }
                }
            }
        }
        // Not only on a crew: work iCloud never confirmed outlives it.
        LabeledContent("Outbox", value: outboxCounts)
        if let refusals { LabeledContent("Not Taken by iCloud", value: refusals) }
        if let membership = sync.membership {
            LabeledContent("Records As", value: membership.memberID.isEmpty ? "Not known yet" : "Known")
            LabeledContent("Crew's Open Runs", value: openRuns)
            Button {
                sendAnswer = "Sending…"
                Task { sendAnswer = "\(await sync.sendNow())" }
            } label: {
                Label("Send Now", systemImage: "arrow.up.circle")
            }
            if let sendAnswer { LabeledContent("Last Send", value: sendAnswer) }
        }
        if let store = sync.openRouteStore { runRows(store) }
        if case .ended = sync.status {
            Button("Clear Ended Message") { sync.dismissEnding() }
        }
        CrewIdentityCheckRow()
    }

    /// The helper's run, standing in for its screen.
    @ViewBuilder
    private func runRows(_ store: ActiveRouteStore) -> some View {
        if store.isActive {
            LabeledContent("Crew Run", value: "\(store.progress.completedStops) of \(store.progress.totalStops) done")
            if let stop = store.currentStop {
                Button("Complete \(stop.clientName)") {
                    runAnswer = "\(store.completeCurrentStop(expecting: stop.id, recordingServices: stop.expectedServiceIDs))"
                }
            }
            if let undo = store.undoOffer {
                Button("Undo \(undo.clientName)") { runAnswer = "\(store.undoLastCompletion(expecting: undo.stopID))" }
            }
            Button("End Crew Route", role: .destructive) {
                store.end()
                runAnswer = "ended"
            }
        } else {
            Button("Start the First Crew Route") { startFirstRoute(store) }
        }
        if let runAnswer { LabeledContent("Last Run Answer", value: runAnswer) }
    }

    private func startFirstRoute(_ store: ActiveRouteStore) {
        let routes = (try? sync.container?.mainContext.fetch(FetchDescriptor<PlowRoute>())) ?? []
        guard let route = routes.filter({ $0.stops?.isEmpty == false }).min(by: { $0.name < $1.name }) else {
            runAnswer = "no route with stops"
            return
        }
        sync.recordWithoutMemberID()
        runAnswer = store.start(route) ? "started" : "another route is running"
    }

    private var outboxCounts: String {
        let entries = sync.outbox.entries()
        func states(_ kind: String, _ some: [CrewOutboxEntry]) -> String {
            let all = some.map { $0.status(on: sync.membership, at: Date()) }
            func count(_ status: CrewOutboxEntry.Status) -> Int { all.filter { $0 == status }.count }
            return "\(all.count) \(kind) (\(count(.held)) held, \(count(.waiting)) waiting, \(count(.sent)) sent, "
                + "\(count(.received)) received, \(count(.notSent)) not sent)"
        }
        return [states("jobs", entries.filter { $0.report != nil }), states("runs", entries.filter { $0.run != nil }),
                states("photos", entries.filter { $0.photo != nil })].joined(separator: ", ")
    }

    private var refusals: String? {
        let problems = sync.outbox.entries().filter { !$0.isConfirmed }.compactMap(\.problem?.rawValue)
        guard !problems.isEmpty else { return nil }
        return Set(problems).sorted().map { problem in "\(problems.filter { $0 == problem }.count) \(problem)" }
            .joined(separator: ", ")
    }

    private var openRuns: String {
        _ = sync.copyRevision
        let runs = sync.openRuns()
        return "\(runs.others.count) others', \(runs.ownElsewhere.count) own elsewhere"
    }

    private var counts: String {
        // Read, so a change to the copy redraws the row.
        _ = sync.copyRevision
        guard let context = sync.container?.mainContext else { return "Not open" }
        let routes = (try? context.fetchCount(FetchDescriptor<PlowRoute>())) ?? 0
        let stops = (try? context.fetchCount(FetchDescriptor<RouteStop>())) ?? 0
        return "\(routes) routes, \(stops) stops"
    }

    static func text(_ status: CrewHelperSync.Status) -> String {
        switch status {
        case .notAMember: "Not on a crew"
        case .reading: "Reading…"
        case .unread(let problem): "Not read yet (\(text(problem)))"
        case .upToDate(let date): "Up to date, \(date.formatted(date: .omitted, time: .standard))"
        case .stale(let date, let problem):
            "From \(date.formatted(date: .omitted, time: .standard)) (\(text(problem)))"
        case .needsUpdate: "Needs a newer PlowR"
        case .needsICloud: "Not signed in to iCloud"
        case .endingPending(let ending, let isFull): "Ending (\(ending.reason))\(isFull ? ", no room" : "")"
        case .ended(let ending): "Ended (\(ending.reason))"
        }
    }

    private static func text(_ problem: CrewHelperSync.Problem) -> String {
        switch problem {
        case .couldNotReach: "couldn't reach iCloud"
        case .notReadYet: "iCloud hasn't sent it"
        case .otherBusiness: "another business's zone"
        case .couldNotStore: "couldn't store it"
        case .iCloud(let code): "iCloud error \(code)"
        }
    }

    private static func text(_ outcome: CrewHelperSync.JoinOutcome) -> String {
        switch outcome {
        case .joined: "Joined"
        case .alreadyOn: "Already on this crew"
        case .ownLink: "This is your own crew"
        case .refused: "Not a PlowR crew invite"
        case .onAnotherCrew: "On another crew"
        case .otherCrewEnded: "The other crew had ended; tap Join again"
        case .needsICloud: "Sign in to iCloud first"
        case .couldNotReach: "Couldn't reach iCloud"
        case .notAccepted: "iCloud refused the invite"
        case .couldNotStore: "Couldn't store it"
        case .unavailable: "Unavailable"
        }
    }

    private static func text(_ outcome: CrewHelperSync.LeaveOutcome) -> String {
        switch outcome {
        case .left: "Left"
        case .hadEnded: "Was already off the crew"
        case .couldNotRemove: "Off the crew, but the copy is still here"
        case .notLeft: "Not left: couldn't reach iCloud"
        case .notAMember: "Not on a crew"
        case .routeRunning: "Not left: a route is running"
        case .jobsWaiting(let left): "Not left: \(left.jobs) jobs not sent"
        }
    }
}
#endif
