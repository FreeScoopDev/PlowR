import SwiftData
import SwiftUI

/// Settings > Your Business > Crew: the owner's side of crew sharing.
/// Invite helpers, see who is invited or joined, remove someone, choose
/// which routes are shared, and stop sharing. What it shows follows
/// `CrewModel.screenState`. Reached only when `CrewFeature.isAvailable`,
/// which is never in a release build.
struct CrewView: View {
    @Environment(\.access) private var access
    @Environment(AuthManager.self) private var authManager
    @Query(sort: \PlowRoute.createdAt) private var allRoutes: [PlowRoute]
    @Query private var profiles: [BusinessProfile]
    @State private var showingWhatHelpersSee = false
    /// Continue was tapped: the invite starts once What Helpers See has
    /// gone, so the system's sheet never opens over one still closing.
    @State private var continueTapped = false
    @State private var showingPaywall = false
    @State private var confirmation: CrewConfirmation?
    @Bindable private var model = CrewModel.shared
    /// The number in Crew Work that needs a look; nil: the row isn't shown.
    @State private var needsALook: Int?
    /// Each helper's latest job, for one whose runs this phone never had.
    @State private var lastJobs: [String: CrewLastRun] = [:]
    @Environment(\.modelContext) private var modelContext

    private var routes: [PlowRoute] {
        allRoutes.filter { $0.operatorID == authManager.userID }
    }

    private var companyName: String {
        BusinessProfiles.current(profiles, operatorID: authManager.userID)?.companyName ?? ""
    }

    var body: some View {
        List {
            crewWorkSection
            switch model.screenState(access: access) {
            case .notSetUp:
                startSection(CrewCopy.intro)
            case .turnedOffElsewhere:
                startSection(CrewCopy.turnedOffElsewhere)
            case .otherBusiness(let companyName):
                messageSection(CrewCopy.otherBusiness(companyName: companyName), symbol: "building.2")
            case .syncOffHere:
                messageSection(CrewCopy.syncOffHere, symbol: "icloud.slash")
            case .signedOut:
                messageSection(CrewCopy.signedOut, symbol: "icloud.slash")
            case .on:
                sharingSections
            case .paused:
                pausedSection
                sharingSections
            }
        }
        .plowRGrouped()
        .navigationTitle("Crew")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if let progress = model.progress {
                ProgressView(progress)
                    .padding(PlowRLayout.space6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .disabled(model.isGettingReady || model.isWorking)
        .task { await model.appeared() }
        .followsCrewWork {
            loadLastJobs()
            guard model.knowsZone || CrewWork.hasAny(operatorID: authManager.userID, in: modelContext) else { return needsALook = nil }
            needsALook = CrewWork.needsALook(operatorID: authManager.userID, waiting: model.sync.waitingWork, in: modelContext)
                .count(where: \.asks)
        }
        // Crew sync doesn't publish what it knows of the zone: read it again
        // whenever its status moves, and the list whenever the share did.
        .onChange(of: model.sync.status) { model.refresh() }
        .onChange(of: model.sync.shareRevision) {
            Task { await model.refreshMembers() }
        }
        .onChange(of: model.members) { loadLastJobs() }
        .onAppear { model.screenIsUp = true }
        .onDisappear { model.screenIsUp = false }
        .sheet(isPresented: $showingWhatHelpersSee, onDismiss: {
            guard continueTapped else { return }
            continueTapped = false
            Task { await model.continueInvite(companyName: companyName, access: access) }
        }, content: {
            NavigationStack {
                WhatHelpersSeeView { continueTapped = true }
            }
        })
        // The system's sheet adds the people; the list is read when it closes.
        .sheet(item: $model.invitation, onDismiss: {
            Task { await model.sharingSheetClosed() }
        }, content: { invitation in
            CrewShareSheet(invitation: invitation)
                .ignoresSafeArea()
        })
        .sheet(isPresented: $showingPaywall) { ProPaywallView() }
        .crewConfirmation($confirmation) { confirmed in
            await model.confirm(confirmed)
        }
        .crewConfirmation($model.question) { confirmed in
            await model.confirm(confirmed)
        }
        .alert("Crew", isPresented: Binding(
            get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.problem ?? "")
        }
    }

    /// Whatever sharing is doing: work that came in stays the business's.
    @ViewBuilder private var crewWorkSection: some View {
        if let needsALook {
            Section {
                NavigationLink { CrewWorkView() } label: {
                    HStack {
                        Label("Crew Work", systemImage: PlowRSymbol.workLog.name)
                            .labelStyle(.settingsLink)
                        Spacer()
                        if needsALook > 0 {
                            Text("\(needsALook)")
                                .foregroundStyle(PlowRColor.inkSecondary)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityValue(needsALook == 0 ? "" : needsALook == 1 ? "1 needs a look" : "\(needsALook) need a look")
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    // MARK: Not sharing

    /// States A and D: what crew sharing is (or why it stopped), and the
    /// way in.
    private func startSection(_ text: String) -> some View {
        Group {
            Section {
                Text(text).foregroundStyle(PlowRColor.ink)
            } footer: {
                if let note = CrewCopy.setupNote(model.sync.status) {
                    SectionNote(verbatim: note)
                }
            }
            .listRowBackground(PlowRColor.surface)
            Section {
                inviteButton
                whatHelpersSeeLink
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    private func messageSection(_ text: String, symbol: String) -> some View {
        Section {
            Label {
                Text(text).foregroundStyle(PlowRColor.ink)
            } icon: {
                Image(systemName: symbol).foregroundStyle(PlowRColor.inkSecondary)
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var pausedSection: some View {
        Section {
            Label {
                Text(CrewCopy.paused).foregroundStyle(PlowRColor.ink)
            } icon: {
                Image(systemName: "pause.circle").foregroundStyle(PlowRColor.Status.owed.text)
            }
            Button("Subscribe Again") { showingPaywall = true }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: Sharing

    private func loadLastJobs() {
        lastJobs = CrewLastRun.fromJobs(of: model.members.compactMap(\.userRecordID), operatorID: authManager.userID,
                                        at: model.sync.now, in: modelContext)
    }

    /// Whoever left by themselves, each until it is dismissed.
    private var leftSection: some View {
        ForEach(model.sync.helpersWhoLeft) { person in
            Section {
                Text(person.leftNotice).foregroundStyle(PlowRColor.ink)
                Button("Dismiss") { model.sync.dismissLeft(person) }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    /// The run a helper is on, or their last; nil for one who hasn't joined, or
    /// whom iCloud hasn't said enough of to know their runs.
    private func runLine(_ member: CrewMember) -> String? {
        guard member.hasJoined, let person = member.userRecordID else { return nil }
        return CrewProgress.helperLine(person, model.sync.helperRuns, kept: model.sync.keptLastRun(of: person), job: lastJobs[person],
                                       at: model.sync.now)
    }

    @ViewBuilder private var sharingSections: some View {
        leftSection
        Section {
            if model.knowsNobodyIsInvited {
                VStack(alignment: .leading, spacing: 4) {
                    Text(CrewCopy.noHelpers).foregroundStyle(PlowRColor.ink)
                    Text(CrewCopy.nobodyInvited)
                        .font(.footnote)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            } else if model.members.isEmpty {
                // Not read yet, or unreadable: the owner may have helpers.
                Text(model.membersReadFailed ? CrewCopy.helpersUnread : CrewCopy.checkingHelpers)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            ForEach(model.members) { member in
                Button { confirmation = model.askToRemove(member) } label: {
                    LabeledContent {
                        Text(member.standing)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(member.name).foregroundStyle(PlowRColor.ink)
                            if let line = runLine(member) {
                                Text(line).font(.footnote).foregroundStyle(PlowRColor.inkSecondary)
                            }
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    // Not a full swipe: the question comes first.
                    Button(member.hasJoined ? "Remove" : "Cancel Invitation") {
                        confirmation = model.askToRemove(member)
                    }
                    .tint(PlowRColor.Status.overdue.fill)
                }
            }
        } header: {
            SectionTitle(verbatim: model.membersKnown || !model.members.isEmpty
                ? CrewCopy.helpersTitle(count: model.members.count)
                : CrewCopy.helpersTitleUnknown)
        } footer: {
            if let note = CrewCopy.invitedNote(model.members) {
                SectionNote(verbatim: note)
            }
        }
        .listRowBackground(PlowRColor.surface)

        Section {
            inviteButton
        } footer: {
            if let note = CrewCopy.limitNote(memberCount: model.members.count) {
                SectionNote(verbatim: note)
            }
        }
        .listRowBackground(PlowRColor.surface)

        Section {
            if routes.isEmpty {
                Text("No routes yet.").foregroundStyle(PlowRColor.inkSecondary)
            }
            ForEach(routes) { route in
                SharedWithCrewToggle(route: route) { Text(route.name) }
            }
        } header: {
            SectionTitle("Shared Routes")
        } footer: {
            SectionNote(verbatim: CrewCopy.sharedRoutesNote)
        }
        .listRowBackground(PlowRColor.surface)

        Section(title: "Status") {
            Text(CrewCopy.statusLine(model.sync.status)).foregroundStyle(PlowRColor.ink)
        }
        .listRowBackground(PlowRColor.surface)

        Section {
            whatHelpersSeeLink
        }
        .listRowBackground(PlowRColor.surface)

        if model.oldItemCount > 0 {
            Section {
                Text(CrewCopy.oldItems(count: model.oldItemCount)).foregroundStyle(PlowRColor.ink)
                Button("Remove from Crew Phones", role: .destructive) {
                    confirmation = model.askToRemoveOldItems()
                }
            }
            .listRowBackground(PlowRColor.surface)
        }

        Section {
            Button("Stop Sharing", role: .destructive) {
                confirmation = model.askToStopSharing()
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: Shared rows

    /// Every invite goes through What Helpers See first. When it can't be
    /// used (the limit is reached, or the plan has ended) it is drawn grey:
    /// iOS left a disabled label black here, which read as a button that
    /// does nothing. At the limit the note under it says why; when paused,
    /// the banner at the top does.
    private var inviteButton: some View {
        let canInvite = model.canInvite(access: access)
        return Button { showingWhatHelpersSee = true } label: {
            Label("Invite a Helper", systemImage: "person.badge.plus")
                .foregroundStyle(canInvite ? AnyShapeStyle(.tint) : AnyShapeStyle(PlowRColor.inkDisabled))
        }
        .disabled(!canInvite)
    }

    private var whatHelpersSeeLink: some View {
        NavigationLink { WhatHelpersSeeView() } label: {
            Label("What Helpers See", systemImage: "eye")
                .labelStyle(.settingsLink)
        }
    }
}
