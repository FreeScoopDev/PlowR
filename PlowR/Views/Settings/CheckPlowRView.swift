import SwiftData
import SwiftUI
import UIKit

/// Settings → Help → Check PlowR: each thing PlowR needs, in plain words
/// with a status colour and the button that fixes it. Never gated: a read
/// only business needs it most. Nothing here changes a record, and no
/// permission is asked without a tap on that line's own button (Location
/// Always is never asked from here: the route screen does that). The words
/// and colours come from `CheckPlowR.lines(from:)`; this screen only
/// gathers the facts (`CheckPlowRGathering`) and runs the fixes, each the
/// call the rest of the app already makes.
struct CheckPlowRView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var facts: CheckPlowR.Facts?
    @State private var problems: [RecentProblems.Entry] = []
    @State private var working: CheckPlowR.Line.Area?
    @State private var restoreFailed = false

    var body: some View {
        Form {
            if let facts {
                ForEach(CheckPlowR.lines(from: facts)) { line in
                    Section(title: line.title) {
                        CheckPlowRLineRow(line: line)
                        if let fix = line.fix {
                            Button {
                                Task { await run(fix, for: line.area) }
                            } label: {
                                Text(working == line.area ? "Working…" : fix.title)
                            }
                            .disabled(working != nil)
                        }
                    }
                    .listRowBackground(PlowRColor.surface)
                }
            } else {
                Section {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
                .listRowBackground(PlowRColor.surface)
            }

            Section {
                if problems.isEmpty {
                    Text("None")
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.message)
                            .font(.subheadline)
                        Text(Self.problemCaption(problem))
                            .font(.caption)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
            } header: {
                SectionTitle("Recent Problems")
            } footer: {
                SectionNote("The last \(RecentProblems.limit) things that went wrong on this device, in PlowR's own words.")
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                SendDiagnosticsButton()
            } footer: {
                SectionNote("Opens an email to PlowR support with what this screen shows, the app and iOS versions, how many records of each kind are on this device and the recent problems. It has no client details. You see it before you send it.")
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle("Check PlowR")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HelpToolbarButton(screen: .checkPlowR)
            }
        }
        .task { await reload() }
        // Back from the Settings app, or a pin search starting or ending.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await reload() } }
        }
        .onChange(of: ImportPins.shared.isRunning) { _, _ in
            Task { await reload() }
        }
        .alert("Couldn't Restore", isPresented: $restoreFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(ProSettingsSection.restoreFailedMessage)
        }
    }

    private func reload() async {
        facts = await CheckPlowRGathering.facts(context: modelContext, operatorID: authManager.userID, access: access)
        problems = RecentProblems.shared.entries
    }

    /// Each fix is the call the app already makes for it.
    private func run(_ fix: CheckPlowR.Line.Fix, for area: CheckPlowR.Line.Area) async {
        working = area
        defer { working = nil }
        switch fix {
        case .openSettings:
            open(UIApplication.openSettingsURLString)
        case .openNotificationSettings:
            open(UIApplication.openNotificationSettingsURLString)
        case .turnOnNotifications:
            _ = await NotificationService.shared.requestAuthorization()
        case .restorePurchases:
            if await !ProSettingsSection.restorePurchases() { restoreFailed = true }
        case .refreshWeather:
            await WeatherRefresh.shared.refreshServiceArea(force: true)
        case .findPins:
            let context = modelContext, operatorID = authManager.userID
            // The same work Import starts; it runs on after this screen closes.
            Task { await ImportPins.shared.startAfterImport(in: context, operatorID: operatorID) }
        }
        await reload()
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { openURL(url) }
    }

    static func problemCaption(_ problem: RecentProblems.Entry) -> String {
        let when = problem.date.formatted(date: .abbreviated, time: .shortened)
        let times = problem.count > 1 ? " · \(problem.count) times" : ""
        return "\(problem.area.rawValue) · \(when)\(times)"
    }
}

/// One Check PlowR line: its icon in the status colour, its title, its
/// state and any detail.
struct CheckPlowRLineRow: View {
    let line: CheckPlowR.Line

    var body: some View {
        IconRow(alignment: .top) {
            Image(systemName: line.symbol)
                .font(.title3)
                .foregroundStyle(Self.colour(for: line.health))
                .frame(width: 28)
                .accessibilityHidden(true)
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                Text(line.state)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(line.health == .info || line.health == .fine
                                     ? PlowRColor.ink : Self.colour(for: line.health))
                if let detail = line.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(line.title): \(line.state)\(line.detail.map { ". \($0)" } ?? "")"))
    }

    /// Fine is done green, worth fixing owed amber, broken overdue red;
    /// information has no colour.
    static func status(for health: CheckPlowR.Line.Health) -> PlowRColor.Status? {
        switch health {
        case .fine: .done
        case .worthFixing: .owed
        case .broken: .overdue
        case .info: nil
        }
    }

    static func colour(for health: CheckPlowR.Line.Health) -> Color {
        status(for: health)?.text ?? PlowRColor.inkSecondary
    }
}

/// Send Diagnostics: Mail to PlowR support with the diagnostics text
/// (`CheckPlowR.diagnostics`), which the user sees before sending. When
/// Mail can't send here, a choice: Open Mail App (a filled-in `mailto:`
/// link for whatever mail app they use; the share sheet if nothing opens
/// it) or Share… (the share sheet, the text starting with the address).
/// The choice is offered because Apple Mail with no account opens the
/// link to its setup screen, a dead end. With no link (too long), the
/// share sheet at once. Nothing is sent by
/// PlowR itself. On Check PlowR and under Contact Support.
struct SendDiagnosticsButton: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(\.openURL) private var openURL
    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @State private var gathering = false
    @State private var mail: DiagnosticsText?
    @State private var share: DiagnosticsText?
    /// Mail can't send: Open Mail App or Share….
    @State private var choice: (text: DiagnosticsText, link: URL)?

    private struct DiagnosticsText: Identifiable {
        let id = UUID()
        let body: String
    }

    var body: some View {
        Button {
            Task { await prepare() }
        } label: {
            Label(gathering ? "Gathering…" : "Send Diagnostics", systemImage: "stethoscope")
        }
        .disabled(gathering)
        .sheet(item: $mail) { text in
            MailComposer(to: [CheckPlowR.supportAddress], subject: CheckPlowR.diagnosticsSubject, body: text.body,
                         onFinish: { _ in })
                .ignoresSafeArea()
        }
        .confirmationDialog("Send Diagnostics", isPresented: Binding(get: { choice != nil },
                                                                     set: { if !$0 { choice = nil } }),
                            titleVisibility: .visible, presenting: choice) { pending in
            Button("Open Mail App") {
                openURL(pending.link) { opened in
                    if !opened { share = pending.text }
                }
            }
            Button("Share…") { share = pending.text }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Send it to \(CheckPlowR.supportAddress).")
        }
        .sheet(item: $share) { text in
            WorkOrderShareSheet(message: text.body)
                .presentationDetents([.medium, .large])
        }
    }

    private func prepare() async {
        gathering = true
        defer { gathering = false }
        let body = await CheckPlowRGathering.diagnostics(context: modelContext, operatorID: authManager.userID,
                                                         access: access)
        if MailComposer.canSend {
            mail = DiagnosticsText(body: body)
        } else if let link = CheckPlowR.mailtoURL(to: CheckPlowR.supportAddress,
                                                  subject: CheckPlowR.diagnosticsSubject, body: body) {
            choice = (DiagnosticsText(body: body), link)
        } else {
            share = DiagnosticsText(body: body)
        }
    }
}
