import SwiftUI

/// Crew mode's Settings: the crew, switching to the phone's own business,
/// Leave Crew, the helper's own Help Guide, Contact Support, the helper's
/// Delete Account & Data, and Legal. No PlowR Pro, Business Profile, Tools,
/// or Data & Backup.
struct CrewSettingsTab: View {
    let sync: CrewHelperSync
    @Environment(AuthManager.self) private var authManager
    @Environment(\.openURL) private var openURL
    @State private var askingToLeave = false
    @State private var leaving = false
    @State private var leaveResult: CrewLeaveResult?
    @State private var showingDelete = false
    @State private var switchRefusal: String?

    private var company: String? { sync.membership?.companyName }
    private var phone: String { sync.membership?.phone ?? "" }

    var body: some View {
        NavigationStack {
            List {
                Section(title: LocalizedStringKey(CrewSettingsCopy.crewSection)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(CrewCompany.capitalized(company)).font(.headline).foregroundStyle(PlowRColor.ink)
                        if !phone.isEmpty {
                            Text(phone).font(.subheadline).foregroundStyle(PlowRColor.inkSecondary)
                        }
                    }
                    if MapLinks.canCall(phone: phone), let call = MapLinks.callLink(phone) {
                        Button { openURL(call) } label: {
                            Label(CrewSettingsCopy.callOffice, systemImage: PlowRSymbol.call.name)
                        }
                    }
                    if let line = CrewSettingsStatus.make(status: sync.status, isChecking: sync.isChecking,
                                                          crewActive: sync.membership?.crewActive ?? true)
                        .text(company: company) {
                        Text(line).font(.subheadline).foregroundStyle(PlowRColor.inkSecondary)
                    }
                    let counts = CrewJobCounts(sync.outbox.entries(), outbox: sync.outbox, membership: sync.activeMembership,
                                               isSignedOut: false)
                    if let line = counts.shortLine(company: company) {
                        Text(line).font(.subheadline).foregroundStyle(PlowRColor.inkSecondary)
                        CrewSendNowRow(sync: sync)
                    }
                    CrewUnsentRows(sync: sync)
                }
                .listRowBackground(PlowRColor.surface)

                Section {
                    // Crew mode with no business signed in goes to the sign-in
                    // screen, which has its way back while on a crew.
                    Button {
                        let outcome = CrewRoleSwitch.toBusiness(crewRouteRunning: sync.openRouteStore?.isActive == true)
                        if case .switched(let role) = outcome {
                            UserDefaults.standard.set(role, forKey: UserRole.key)
                        } else {
                            switchRefusal = CrewRoleSwitch.refusal(outcome)
                        }
                    } label: {
                        Label(authManager.isSignedIn ? CrewSettingsCopy.switchToBusiness : CrewSettingsCopy.useForOwnBusiness,
                              systemImage: "arrow.left.arrow.right")
                    }
                    if leaving {
                        HStack(spacing: PlowRLayout.space2) {
                            ProgressView()
                            Text(CrewSettingsCopy.leaving).foregroundStyle(PlowRColor.inkSecondary)
                        }
                    } else if sync.activeMembership != nil {
                        Button(role: .destructive) {
                            if sync.openRouteStore?.isActive == true { leaveResult = .routeRunning } else { askingToLeave = true }
                        } label: {
                            Label(CrewSettingsCopy.leaveCrew, systemImage: "rectangle.portrait.and.arrow.right")
                                .foregroundStyle(PlowRColor.Status.overdue.text)
                        }
                    }
                }
                .listRowBackground(PlowRColor.surface)

                Section(title: "Help") {
                    NavigationLink {
                        HelpGuideView(guide: .forHelper, showsBusinessLinks: false)
                    } label: {
                        Label("Help Guide", systemImage: PlowRSymbol.help.name)
                            .labelStyle(.settingsLink)
                    }
                    Button {
                        if let url = URL(string: "mailto:\(CheckPlowR.supportAddress)?subject=PlowR%20Support") {
                            openURL(url)
                        }
                    } label: {
                        Label("Contact Support", systemImage: "envelope")
                    }
                }
                .listRowBackground(PlowRColor.surface)

                Section(title: "Account") {
                    NavigationLink {
                        CrewDeleteDataView(sync: sync)
                    } label: {
                        Text(CrewSettingsCopy.deleteAccount).foregroundStyle(PlowRColor.Status.overdue.text)
                    }
                }
                .listRowBackground(PlowRColor.surface)

                Section(title: "Legal") {
                    if let url = URL(string: "https://getplowr.app/privacy-policy.html") {
                        Link("Privacy Policy", destination: url)
                    }
                    if let url = URL(string: "https://getplowr.app/terms-of-service.html") {
                        Link("Terms of Service", destination: url)
                    }
                    NavigationLink("Font Licenses") { FontLicenseView() }
                }
                .listRowBackground(PlowRColor.surface)

                #if DEBUG
                Section(title: "Developer") {
                    CrewHelperDebugRows()
                }
                .listRowBackground(PlowRColor.surface)
                #endif
            }
            .plowRGrouped()
            .navigationTitle("Settings")
            .navigationDestination(isPresented: $showingDelete) { CrewDeleteDataView(sync: sync) }
            .alert(CrewSettingsCopy.leaveTitle(company: company), isPresented: $askingToLeave) {
                Button(CrewSettingsCopy.leaveCrew, role: .destructive) { Task { await leave() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(CrewSettingsCopy.leaveText(company: company))
            }
            .alert(leaveResult?.title(company: company) ?? "",
                   isPresented: Binding(get: { leaveResult != nil }, set: { if !$0 { leaveResult = nil } })) {
                if case .jobsWaiting = leaveResult {
                    Button(CrewUnsentCopy.trySending) { Task { await leave() } }
                    Button(CrewUnsentCopy.leaveAnyway, role: .destructive) { Task { await leave(leavingJobs: true) } }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: {
                if let text = leaveResult?.text(company: company) { Text(text) }
            }
            .alert(switchRefusal ?? "", isPresented: Binding(get: { switchRefusal != nil }, set: { if !$0 { switchRefusal = nil } })) {
                Button("OK", role: .cancel) {}
            }
            #if DEBUG
            .task { await showSampleState() }
            #endif
        }
    }

    /// iCloud first, then the copy (`CrewHelperSync.leave`). Left, or
    /// already ended: crew mode goes with the crew, and the app's root says
    /// so. Otherwise this screen says what happened.
    private func leave(leavingJobs: Bool = false) async {
        leaving = true
        let result = CrewLeaveResult.make(await sync.leave(leavingJobs: leavingJobs), status: sync.status)
        leaving = false
        if result != .endingSays { leaveResult = result }
    }

    #if DEBUG
    /// The sample states about Settings: the Leave question, Leave with no
    /// iCloud, and the helper's delete screen.
    private func showSampleState() async {
        guard let demo = CrewHelperDemo.current, demo.takeSettingsAction() else { return }
        // After the sample copy is read, as a person would be (a cold
        // simulator can take a few seconds), then a moment on screen.
        for _ in 0..<100 {
            if case .upToDate = sync.status { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(600))
        switch demo.state {
        case .leave: askingToLeave = true
        case .cantleave, .leaveunsent: await leave()
        case .delete: showingDelete = true
        default: break
        }
    }
    #endif
}

/// The helper's Delete Account & Data: Leave Crew & Delete. No business data
/// is involved; on a phone with a business signed in it says that business
/// is not deleted, so the label can't be read as deleting it.
struct CrewDeleteDataView: View {
    let sync: CrewHelperSync
    @Environment(AuthManager.self) private var authManager
    @State private var confirming = false
    @State private var deleting = false

    private var company: String? { sync.membership?.companyName }
    private var lines: [String] {
        CrewSettingsCopy.deleteLines(company: company, businessSignedIn: authManager.isSignedIn, risk: risk,
                                     hasSent: sync.hasSentJobs, isOver: sync.activeMembership == nil)
    }
    private var risk: CrewWorkAtRisk { sync.workAtRisk }

    var body: some View {
        List {
            Section {
                Button { confirming = true } label: {
                    Label {
                        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                            Text(CrewSettingsCopy.leaveAndDelete)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(PlowRColor.Status.overdue.text)
                            ForEach(lines, id: \.self) { line in
                                Text(line)
                                    .font(.subheadline)
                                    .foregroundStyle(PlowRColor.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, PlowRLayout.space1)
                    } icon: {
                        Image(systemName: PlowRSymbol.delete.name).foregroundStyle(PlowRColor.Status.overdue.text)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .disabled(deleting)
                if deleting {
                    HStack(spacing: PlowRLayout.space2) {
                        ProgressView()
                        Text(CrewSettingsCopy.leaving).foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle("Delete Account & Data")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(lines.first ?? "", isPresented: $confirming, titleVisibility: .visible) {
            Button(CrewSettingsCopy.leaveAndDelete, role: .destructive) {
                Task {
                    deleting = true
                    // The crew goes, and crew mode with it: what is left to
                    // say is said from the app's root (`CrewHelperSync.notice`).
                    _ = await sync.leaveAndDelete()
                    deleting = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text((risk.deleteLines + (authManager.isSignedIn ? [CrewSettingsCopy.ownBusinessNotDeleted] : [])).joined(separator: " "))
        }
    }
}
