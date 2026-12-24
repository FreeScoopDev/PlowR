import SwiftData
import SwiftUI

/// Settings > Crew > Crew Work, and Home's row: what helpers did that needs the
/// owner (`CrewWork.needsALook`), then their last 30 days by day. A business
/// that can only read sees it all and changes nothing.
struct CrewWorkView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    /// nil until first worked out.
    @State private var loaded: Loaded?
    @State private var asked: CrewAsk?
    @State private var opened: ServiceRecord?

    private struct Loaded {
        var looks: [CrewLook]
        var days: [(day: Date, rows: [CrewWorkRow])]
    }

    var body: some View {
        List {
            if let loaded {
                if loaded.looks.isEmpty && loaded.days.isEmpty {
                    ContentUnavailableView {
                        Label("No crew work yet", systemImage: PlowRSymbol.workLog.name)
                    } description: {
                        Text("Jobs your helpers record show up here and in the Service Log.")
                    }
                    .listRowBackground(Color.clear)   // the empty state sits on the page
                }
                if !loaded.looks.isEmpty {
                    Section(title: "Needs a Look") {
                        ForEach(loaded.looks) { look in row(look) }
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                ForEach(loaded.days, id: \.day) { group in
                    Section(title: WorkLog.dayTitle(group.day)) {
                        ForEach(group.rows) { row in workRow(row) }
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                .listRowBackground(PlowRColor.surface)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        }
        .plowRGrouped()
        .navigationTitle("Crew Work")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { page(of: $0) }
        .followsCrewWork(load)
        .crewAnswers($asked, openJob: { opened = $0 }, done: { _ in load() })
    }

    private func load() {
        let waiting = CrewSync.shared.waitingWork
        loaded = Loaded(looks: CrewWork.needsALook(operatorID: authManager.userID, waiting: waiting, in: modelContext),
                        days: CrewWork.days(operatorID: authManager.userID, waiting: waiting,
                                            unreadable: CrewSync.shared.unreadablePhotoCount, in: modelContext))
    }

    private func page(of job: ServiceRecord) -> some View {
        let id = UUID(uuidString: job.clientID) ?? UUID()
        let client = try? modelContext.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.id == id })).first
        return ServiceRecordDetailView(record: job, client: client)
    }

    private func row(_ look: CrewLook) -> some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space3) {
            if case .job(let job) = look.subject {
                Button { opened = job } label: {
                    HStack {
                        heading(look.title, look.detail)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(PlowRColor.inkSecondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the job")
            } else if !look.title.isEmpty {
                heading(look.title, look.detail)
            }
            ForEach(look.reasons) { reason in
                CrewReasonView(reason: reason, look: look) { asked = $0 }
            }
        }
        .padding(.vertical, PlowRLayout.space1)
    }

    @ViewBuilder private func workRow(_ row: CrewWorkRow) -> some View {
        let text = VStack(alignment: .leading, spacing: 2) {
            heading(row.title, row.detail)
            if let note = row.photosNote {
                Text(note).font(.caption).foregroundStyle(PlowRColor.Status.owed.text)
            }
        }
        if let job = row.job {
            NavigationLink { page(of: job) } label: { text }
        } else {
            text.accessibilityElement(children: .combine)
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(PlowRColor.ink)
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(PlowRColor.inkSecondary) }
        }
        .accessibilityElement(children: .combine)
    }
}
