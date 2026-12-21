#if DEBUG
import SwiftData
import SwiftUI

/// Settings > Developer, standing in for the helper's screens until they
/// are built: the invite waiting for Join, where the helper's sync stands,
/// what the copy holds, and Leave. Debug builds only.
struct CrewHelperDebugRows: View {
    @State private var answer: String?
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
        if case .ended = sync.status {
            Button("Clear Ended Message") { sync.dismissEnding() }
        }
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
        }
    }
}
#endif
