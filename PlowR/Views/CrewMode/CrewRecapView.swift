import SwiftData
import SwiftUI

/// After a helper's run: what happened at each stop, and whether each job
/// left the phone. It can be closed with jobs still waiting.
struct CrewRecapView: View {
    let sync: CrewHelperSync
    let recap: CrewRecap
    let company: String?
    let onDone: () -> Void

    @Query private var services: [ServiceItem]
    @State private var job: CrewOpenJob?

    var body: some View {
        let entries = sync.outbox.entries()
        let counts = CrewJobCounts(recap.entries(in: entries), outbox: sync.outbox, membership: sync.membership,
                                   isSignedOut: sync.status == .needsICloud)
        List {
            Section {
                VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                    Text(recap.title).font(PlowRFont.title).foregroundStyle(PlowRColor.ink)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle = recap.subtitle { Text(subtitle).foregroundStyle(PlowRColor.inkSecondary) }
                }
                if let proof = counts.proof(company: company) {
                    Text(proof).foregroundStyle(PlowRColor.ink)
                }
                if let lost = recap.lost {
                    Label(lost, systemImage: PlowRSymbol.warning.name).foregroundStyle(PlowRColor.ink)
                }
                if counts.waiting > 0 { CrewSendNowRow(sync: sync) }
            }
            .listRowBackground(PlowRColor.surface)
            Section(title: "Stops") {
                ForEach(recap.rows(entries, names: services.namesByID, outbox: sync.outbox,
                                   membership: sync.membership)) { row in
                    if row.opensJob {
                        Button { open(row) } label: { CrewJobRowView(row: row, company: company, opens: true) }
                            .buttonStyle(.plain)
                    } else {
                        CrewJobRowView(row: row, company: company)
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle(recap.routeName)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .safeAreaInset(edge: .bottom) {
            Button(action: onDone) { Text("Done").frame(maxWidth: .infinity) }
                .buttonStyle(.plowRAction)
                .padding(.horizontal)
                .padding(.vertical, PlowRLayout.space2)
                .background(.ultraThinMaterial)
        }
        .sheet(item: $job) { open in
            CrewRecordJobView(form: Binding(get: { open.form }, set: { open.form = $0 }), company: company, isReceived: open.isReceived) {
                CrewJobSaving.save($0, to: open.id, outbox: sync.outbox)
            }
        }
        // Their rows say which photos went.
        .onAppear { sync.outbox.noteToldNotSent(of: Set(recap.entries(in: sync.outbox.entries()).map(\.name))) }
    }

    private func open(_ row: CrewJobRow) {
        guard let report = sync.outbox.entry(named: row.id)?.report else { return }
        job = CrewOpenJob(id: row.id, form: CrewJobForm(
            services: CrewJobForm.services(services, expected: [], kept: report.completedServiceIDs), report: report),
                          isReceived: row.status == .received)
    }
}

@MainActor
@Observable
private final class CrewOpenJob: Identifiable {
    nonisolated let id: String
    var form: CrewJobForm
    let isReceived: Bool

    init(id: String, form: CrewJobForm, isReceived: Bool) {
        self.id = id
        self.form = form
        self.isReceived = isReceived
    }
}

extension [ServiceItem] {
    /// Their names, by ID. Never a price.
    var namesByID: [String: String] {
        Dictionary(map { ($0.id.uuidString, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}

/// The last week's jobs, and any still waiting, with where each stands.
struct CrewSentWorkView: View {
    let sync: CrewHelperSync
    let company: String?
    @Query private var services: [ServiceItem]

    var body: some View {
        let entries = sync.outbox.entries()
        let now = Date()
        let groups = CrewSentWork.groups(entries, names: services.namesByID, outbox: sync.outbox,
                                         membership: sync.membership, now: now)
        let counts = CrewJobCounts(entries, outbox: sync.outbox, membership: sync.membership,
                                   isSignedOut: sync.status == .needsICloud)
        List {
            if let line = counts.line(company: company) {
                Section {
                    Text(line).foregroundStyle(PlowRColor.ink)
                    CrewSendNowRow(sync: sync)
                }
                .listRowBackground(PlowRColor.surface)
            }
            ForEach(groups) { group in
                Section(title: group.title(now: now)) {
                    ForEach(group.rows) { CrewJobRowView(row: $0, company: company) }
                }
                .listRowBackground(PlowRColor.surface)
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .overlay { if groups.isEmpty { ContentUnavailableView(CrewRunCopy.sentWorkEmpty, systemImage: PlowRSymbol.workLog.name) } }
        .navigationTitle(CrewRunCopy.sentWork)
        .onAppear { sync.outbox.noteToldNotSent(of: Set(sync.outbox.entries().map(\.name))) }
    }
}

/// One stop: what happened there, and whether its job left the phone.
struct CrewJobRowView: View {
    let row: CrewJobRow
    let company: String?
    var opens = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.headline).foregroundStyle(PlowRColor.ink)
                Text(row.result.text).font(.subheadline).foregroundStyle(PlowRColor.inkSecondary)
                if !row.work.isEmpty {
                    Text(row.work.joined(separator: ", ")).font(.subheadline).foregroundStyle(PlowRColor.inkSecondary)
                }
                if let photos = row.photos {
                    Text(photos).font(.subheadline).foregroundStyle(PlowRColor.inkSecondary)
                }
                if let state = row.state(company: company) {
                    StatusChip(state, status: chipStatus).padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            if opens {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(PlowRColor.inkSecondary).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var chipStatus: PlowRColor.Status {
        switch row.status {
        case .sent, .received: .done
        case .notSent: .overdue
        case .held, .waiting, nil: .owed
        }
    }
}

/// Send Now, and what came of it: it always ends, whatever iCloud does.
struct CrewSendNowRow: View {
    let sync: CrewHelperSync
    @State private var isSending = false
    @State private var hadNoLuck = false

    var body: some View {
        if isSending {
            HStack(spacing: PlowRLayout.space2) {
                ProgressView()
                Text(CrewRunCopy.sending).foregroundStyle(PlowRColor.inkSecondary)
            }
        } else {
            Button { Task { await send() } } label: {
                Label(CrewRunCopy.sendNow, systemImage: "arrow.up.circle")
            }
            if hadNoLuck { Text(CrewRunCopy.stillWaiting).foregroundStyle(PlowRColor.inkSecondary) }
        }
    }

    private func send() async {
        hadNoLuck = false
        isSending = true
        _ = await sync.sendNow()
        isSending = false
        // From the jobs themselves; this row goes when none waits.
        let counts = CrewJobCounts(sync.outbox.entries(), outbox: sync.outbox, membership: sync.membership, isSignedOut: false)
        hadNoLuck = counts.waiting > 0
        if hadNoLuck { AccessibilityNotification.Announcement(CrewRunCopy.stillWaiting).post() }
    }
}
