import Combine
import CoreData
import SwiftData
import SwiftUI

/// A button of a reason was tapped (`.crewAnswers`).
struct CrewAsk {
    let look: CrewLook
    let reason: CrewLookReason.Kind
    let action: CrewLookReason.Action

    /// Answering is an edit. Looking isn't: a business that can only read can
    /// open the job, and see what its helper changed.
    var gate: (Access) -> ProGate? {
        switch action {
        case .openJob, .seeChanges: { _ in nil }
        default: { ProGate.edit($0) }
        }
    }
}

/// One reason, and its buttons: side by side if they fit, else one under another.
struct CrewReasonView: View {
    let reason: CrewLookReason
    let look: CrewLook
    let ask: (CrewAsk) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
            Text(reason.text)
                .font(.subheadline)
                .foregroundStyle(PlowRColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            if !reason.actions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PlowRLayout.space2) { buttons }
                    // Each keeps its own 44 pt; larger text fills it, and they'd touch.
                    VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? PlowRLayout.space2 : 0) { buttons }
                }
            }
        }
    }

    private var buttons: some View {
        ForEach(reason.actions, id: \.self) { action in
            let isDelete = [.deleteJob, .deletePhotos].contains(action)
            Button(CrewLookReason.title(of: action, performer: look.performer)) {
                ask(CrewAsk(look: look, reason: reason.kind, action: action))
            }
            .buttonStyle(.plowRRowAction(isDelete ? .overdue : nil))
            // Several jobs on one screen have the same buttons.
            .accessibilityHint(look.title)
        }
    }
}

extension View {
    /// Does what a reason's button says, asking first what has to be asked:
    /// which client, or whether to delete. `done` once something changed.
    func crewAnswers(_ asked: Binding<CrewAsk?>, openJob: @escaping (ServiceRecord) -> Void = { _ in },
                     done: @escaping (CrewAsk) -> Void) -> some View {
        modifier(CrewAnswers(asked: asked, openJob: openJob, done: done))
    }

    /// Runs `load` when the screen appears, and again whenever a helper's work
    /// may have moved: a save, iCloud's changes, the app coming back.
    func followsCrewWork(_ load: @escaping () -> Void) -> some View { modifier(FollowsCrewWork(load: load)) }
}

private struct FollowsCrewWork: ViewModifier {
    let load: () -> Void
    @State private var refresh = UnbilledWorkRefresh(followsSaves: true)
    @Environment(AuthManager.self) private var authManager
    @Environment(\.scenePhase) private var scenePhase

    private struct Key: Equatable {
        var refresh: UnbilledWorkRefresh
        var work: Int
        var userID: String
    }

    func body(content: Content) -> some View {
        if CrewFeature.isAvailable {
            content
                .onAppear { refresh.visible = true }
                .onDisappear { refresh.visible = false }
                .task(id: Key(refresh: refresh, work: CrewSync.shared.workRevision, userID: authManager.userID)) {
                    guard refresh.mayRecompute, !authManager.userID.isEmpty else { return }
                    await Task.yield()   // after the first paint
                    guard !Task.isCancelled else { return }
                    load()
                }
                .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)
                    .merge(with: NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange))
                    .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)) { _ in refresh.storeChanged() }
                .onChange(of: scenePhase) { _, phase in if phase == .active { refresh.becameActive() } }
        } else {
            content
        }
    }
}

private struct CrewAnswers: ViewModifier {
    @Binding var asked: CrewAsk?
    let openJob: (ServiceRecord) -> Void
    let done: (CrewAsk) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @State private var gate: ProGate?
    @State private var failure: SaveOrAlert.Failure?
    @State private var changesOf: ServiceRecord?
    /// What Choose Client, or Save to Client's Photos, is for.
    @State private var needsClient: CrewAsk?
    @State private var choosingClient = false
    @State private var client: Client?
    @State private var choosingPlace = false
    @State private var deleting: CrewAsk?
    @State private var notice: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: asked == nil) { _, isNil in
                guard !isNil, let ask = asked else { return }
                asked = nil
                $gate.unless(ask.gate(access)) { start(ask) }
            }
            .sheet(item: $changesOf) { CrewChangesView(job: $0, isLocked: ServiceLog.servicesLocked($0, in: modelContext)) }
            .sheet(isPresented: $choosingClient, onDismiss: clientChosen) {
                ClientPickerForProposalView(newClientKind: .existingCustomer, emptyMessage: "Add the client this work was for.") { client = $0 }
            }
            // In the middle of the screen: there is no row to point at on iPad.
            .alert("Which of their places?", isPresented: $choosingPlace) {
                if let client {
                    ForEach(Place.all(of: client), id: \.id) { place in
                        Button(place.address.isEmpty ? place.label : "\(place.label): \(place.address)") { save(client, at: place) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert(deleting.map { Self.question($0) } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { ask in
                Button(ask.action == .dontAdd ? "Don't Add" : "Delete", role: .destructive) { remove(ask) }
                Button("Cancel", role: .cancel) {}
            } message: { Text(Self.consequence(of: $0)) }
            .alert("Crew Work", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(notice ?? "") }
            .saveFailureAlert($failure)
            .proGateSheet($gate)
    }

    private func start(_ ask: CrewAsk) {
        switch (ask.action, ask.look.subject) {
        case (.openJob, .job(let job)): openJob(job)
        case (.seeChanges, .job(let job)): changesOf = job
        case (.chooseClient, _), (.savePhotos, _):
            (needsClient, client) = (ask, nil)
            choosingClient = true
        case (.deleteJob, _), (.dontAdd, _), (.deletePhotos, _): deleting = ask
        case (.addToLog, .report(let report)):
            Task {
                if await !CrewSync.shared.addToLog(report: report.id) {
                    notice = "This job couldn't be added yet. Check your connection, then try again."
                }
                done(ask)
            }
        case (.dismiss, .report(let report)):
            CrewSync.shared.dismiss(report: report.id)
            done(ask)
        case (_, .job(let job)): answer(ask, on: job)
        default: break
        }
    }

    private func answer(_ ask: CrewAsk, on job: ServiceRecord) {
        failure = CrewWork.answer(ask.action, to: ask.reason, on: job, in: modelContext)
        done(ask)
    }

    // MARK: Which client

    private func clientChosen() {
        guard let ask = needsClient, let client else { return }
        if case .photos(let photos) = ask.look.subject {
            let id = client.id.uuidString
            Task {
                let left = await CrewSync.shared.savePhotos(photos.names, toClient: id)
                if left > 0 { notice = PhotoNotice.message(notAdded: left) + "." }
                done(ask)
            }
        } else if let place = CrewWork.onlyPlace(of: client) {
            save(client, at: place)
        } else {
            choosingPlace = true
        }
    }

    private func save(_ client: Client, at place: Place) {
        guard let ask = needsClient, case .job(let job) = ask.look.subject else { return }
        failure = CrewWork.chooseClient(client, at: place, for: job, in: modelContext)
        done(ask)
    }

    // MARK: Deleting

    private static func question(_ ask: CrewAsk) -> String {
        switch ask.look.subject {
        case .photos(let photos): photos.names.count == 1 ? "Delete this photo?" : "Delete these \(photos.names.count) photos?"
        case .report: "Leave this job out?"
        default: "Delete this job?"
        }
    }

    private static func consequence(of ask: CrewAsk) -> String {
        switch ask.look.subject {
        case .job(let job): ServiceRecordDetailView.deleteMessage(for: job)
        case .report: "It won't be in Jobs. This can't be undone."
        default: "This can't be undone."
        }
    }

    private func remove(_ ask: CrewAsk) {
        switch ask.look.subject {
        case .job(let job): return answer(ask, on: job)
        case .report(let report): CrewSync.shared.dontAdd(report: report.id)
        case .photos(let photos): CrewSync.shared.deletePhotos(photos.names)
        case .note: return
        }
        done(ask)
    }
}

/// What a helper's report says and the job doesn't (`CrewTakenIn`), to look at:
/// the job is changed on its own page.
struct CrewChangesView: View {
    let job: ServiceRecord
    /// Its services are on an invoice (`ServiceLog.servicesLocked`).
    let isLocked: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let taken = job.takenIn ?? .unknown, who = job.performedByName
        let removed = taken.notRemoved ?? []
        NavigationStack {
            List {
                if taken.passedAs != nil {
                    Section(title: "The Stop") {
                        Text(job.passText == "couldn't service" ? "Couldn't service" : "Below trigger")
                        if let note = taken.passNote { Text(note).foregroundStyle(PlowRColor.inkSecondary) }
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                lines(taken.notApplied, title: "Added or Changed")
                lines(removed, title: "Taken Off")
                if taken.timesNotApplied == true {
                    Section(title: "Date and Time") {
                        if let done = taken.finishedAt {
                            LabeledContent("Done", value: done.formatted(date: .abbreviated, time: .shortened))
                        }
                        LabeledContent(ServiceLog.minutesLabel, value: "\(Int(taken.minutes.rounded()))")
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                Section {
                    if taken.passedAs == nil, taken.notApplied.isEmpty, removed.isEmpty, taken.timesNotApplied != true {
                        Text("\(who) changed this job back to done. It's still no charge, as you chose.")
                    }
                } footer: {
                    SectionNote(verbatim: CrewWork.changesNote(isLocked: isLocked))
                }
                .listRowBackground(PlowRColor.surface)
            }
            .plowRGrouped()
            .navigationTitle(who == CrewImportRules.unnamedHelper ? "The Helper's Changes" : "\(who)'s Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    @ViewBuilder private func lines(_ lines: [ServiceRecord.Line], title: LocalizedStringKey) -> some View {
        if !lines.isEmpty {
            Section(title: title) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    LabeledContent(line.name, value: line.needsPrice == true ? "No price yet" : Money.text(line.price))
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }
}
