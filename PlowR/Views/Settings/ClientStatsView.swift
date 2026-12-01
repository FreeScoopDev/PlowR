import SwiftUI
import SwiftData

struct ClientStatsView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(\.access) private var access
    @Environment(\.modelContext) private var modelContext
    @State private var gate: ProGate?
    @Query private var allClients: [Client]
    @Query private var allProposals: [Proposal]
    @Query private var profiles: [BusinessProfile]

    @State private var shareItem: IdentifiableURL? = nil
    /// The report's PDF couldn't be written.
    @State private var shareFailure: ShareFile.Failure?

    private var myClients: [Client] {
        allClients.filter { $0.operatorID == authManager.userID }
    }

    private var activeClients: [Client] {
        myClients.filter { $0.totalVisits > 0 }.sorted { $0.totalVisits > $1.totalVisits }
    }

    private var inactiveClients: [Client] {
        myClients.filter { $0.totalVisits == 0 }.sorted { ClientSearch.byName($0, $1) }
    }

    private var totalVisits: Int { myClients.reduce(0) { $0 + $1.totalVisits } }

    private var totalMinutes: Double { myClients.reduce(0) { $0 + $1.totalServiceMinutes } }

    private var totalRevenue: Double {
        Payments.received(allProposals.filter { $0.operatorID == authManager.userID })
    }

    /// Tips received, all of them in Revenue.
    private var totalTips: Double {
        Payments.tips(allProposals.filter { $0.operatorID == authManager.userID },
                      in: DateInterval(start: .distantPast, end: .distantFuture))
    }

    private var totalOutstanding: Double {
        Payments.owed(allProposals.filter { $0.operatorID == authManager.userID })
    }

    private func outstanding(for client: Client) -> Double {
        ClientMoney.owed(by: client.id.uuidString, operatorID: authManager.userID, in: allProposals)
    }

    // MARK: - Monthly Revenue

    private struct MonthBucket: Identifiable {
        let id: String // "YYYY-MM"
        let label: String
        let revenue: Double
        let outstanding: Double
    }

    /// Money by month (Payments.byMonth): received when it came, owed by
    /// when the invoice went out.
    private var monthlyBuckets: [MonthBucket] {
        Payments.byMonth(allProposals.filter { $0.operatorID == authManager.userID }).map { month in
            MonthBucket(id: month.start.formatted(.iso8601.year().month()),
                        label: month.start.formatted(.dateTime.month(.abbreviated).year()),
                        revenue: month.received, outstanding: month.owed)
        }
    }

    var body: some View {
        List {
            summarySection
            if !monthlyBuckets.isEmpty { monthlyRevenueSection }
            activitySection
            if !inactiveClients.isEmpty { inactiveSection }
        }
        .plowRGrouped()
        .navigationTitle("Reports")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // The Season Report, for the period chosen.
                Menu {
                    Section("Season Report") {
                        ForEach(SeasonReport.Period.allCases) { period in
                            Button(period.title) {
                                $gate.unless(ProGate.makeReport(access)) { shareItem = buildReportURL(for: period) }
                            }
                        }
                    }
                } label: {
                    Label("Share Season Report", systemImage: "square.and.arrow.up")
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(url: item.url)
        }
        .proGateSheet($gate)
        .shareFileAlert($shareFailure)
    }

    private var summarySection: some View {
        Section {
            StatTileRow {
                StatTile(
                    value: "\(totalVisits)",
                    label: "Visits"
                )
                StatTile(
                    value: Money.whole(totalRevenue),
                    label: "Revenue",
                    status: .done
                )
                // Outstanding is amber (owed) everywhere; red is for overdue.
                StatTile(
                    value: Money.whole(totalOutstanding),
                    label: "Outstanding",
                    status: totalOutstanding > 0 ? .owed : nil
                )
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))

            if totalTips > 0 {
                LabeledContent("Tips", value: Money.text(totalTips))
                    .font(.subheadline)
            }
            if totalMinutes > 0 {
                let hours = Int(totalMinutes) / 60
                let mins = Int(totalMinutes) % 60
                let timeString = hours > 0 ? "\(hours)h \(mins)m" : "\(mins) min"
                LabeledContent(ServiceLog.totalTimeLabel, value: timeString)
                    .font(.subheadline)
            }
        } header: {
            Text("Season Summary")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            SectionNote("Stats are recorded automatically when route stops are completed.")
                .font(.caption)
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var monthlyRevenueSection: some View {
        let maxTotal = monthlyBuckets.map { $0.revenue + $0.outstanding }.max() ?? 1
        return Section {
            ForEach(monthlyBuckets) { bucket in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(bucket.label)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            if bucket.revenue > 0 {
                                Text(Money.whole(bucket.revenue))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PlowRColor.Status.done.text)
                            }
                            if bucket.outstanding > 0 {
                                Text(Money.whole(bucket.outstanding))
                                    .font(.caption)
                                    .foregroundStyle(PlowRColor.Status.owed.text)
                            }
                        }
                    }
                    HStack(spacing: 2) {
                        let revRatio = CGFloat(bucket.revenue / maxTotal)
                        let outRatio = CGFloat(bucket.outstanding / maxTotal)
                        if revRatio > 0 {
                            Capsule()
                                .fill(PlowRColor.Status.done.fill)
                                .frame(width: max(revRatio * 200, 4), height: 6)
                        }
                        if outRatio > 0 {
                            Capsule()
                                .fill(PlowRColor.Status.owed.fill.opacity(0.7))
                                .frame(width: max(outRatio * 200, 4), height: 6)
                        }
                        Spacer()
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Revenue by Month")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            HStack(spacing: 16) {
                Label("Collected", systemImage: "square.fill").foregroundStyle(PlowRColor.Status.done.fill)
                Label("Outstanding", systemImage: "square.fill").foregroundStyle(PlowRColor.Status.owed.fill)
            }
            .font(.caption)
        }
        .listRowBackground(PlowRColor.surface)
    }

    @ViewBuilder
    private var activitySection: some View {
        if activeClients.isEmpty {
            Section(title: "Clients by Activity") {
                Text("No service history recorded yet")
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .font(.subheadline)
            }
            .listRowBackground(PlowRColor.surface)
        } else {
            Section(title: "Clients by Activity") {
                ForEach(activeClients) { client in
                    clientRow(client)
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    private var inactiveSection: some View {
        Section(title: "Never Serviced") {
            ForEach(inactiveClients) { client in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(client.name)
                            .font(.subheadline)
                        if !client.address.isEmpty {
                            Text(client.address)
                                .font(.caption)
                                .foregroundStyle(PlowRColor.inkSecondary)
                        }
                    }
                    Spacer()
                    Text("No visits")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                .padding(.vertical, 2)
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    private func clientRow(_ client: Client) -> some View {
        let balance = outstanding(for: client)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(client.name)
                        .font(.subheadline.weight(.semibold))
                    if !client.address.isEmpty {
                        Text(client.address)
                            .font(.caption)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
                Spacer()
                StatusChip("\(client.totalVisits) visit\(client.totalVisits == 1 ? "" : "s")", status: .neutral)
            }
            HStack(spacing: 12) {
                if let last = client.lastServiceDate {
                    Label(last.formatted(.dateTime.month(.abbreviated).day().year()), systemImage: "clock.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                if client.averageServiceMinutes > 0 {
                    Label(String(format: "~%.0f min avg", client.averageServiceMinutes), systemImage: "timer")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
            if balance > 0 {
                Label(
                    Money.text(balance),
                    systemImage: "exclamationmark.circle.fill"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(PlowRColor.Status.owed.text)                // outstanding, as everywhere
            }
        }
        .padding(.vertical, 4)
    }

    /// The Service Log, fetched when a report is made, not kept on screen.
    private func myRecords() -> [ServiceRecord] {
        let operatorID = authManager.userID
        return (try? modelContext.fetch(FetchDescriptor<ServiceRecord>(
            predicate: #Predicate { $0.operatorID == operatorID }))) ?? []
    }

    private func buildReportURL(for period: SeasonReport.Period) -> IdentifiableURL? {
        let profile = BusinessProfiles.current(profiles, operatorID: authManager.userID)
        let myProposals = allProposals.filter { $0.operatorID == authManager.userID }
        let data = PDFGenerator.generateSeasonReport(
            clients: myClients,
            proposals: myProposals,
            records: myRecords(),
            period: period,
            profile: profile,
            madeWithPlowR: access.showsMadeWithPlowR
        )
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlowR_Season_Report.pdf")
        switch ShareFile.write(data, to: url) {
        case .success(let url): return IdentifiableURL(url: url)
        case .failure(let failure):
            shareFailure = failure
            return nil
        }
    }
}

private struct IdentifiableURL: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uvc: UIActivityViewController, context: Context) {}
}
