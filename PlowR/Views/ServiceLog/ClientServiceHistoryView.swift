import SwiftUI
import SwiftData

/// A client's Service History: every job in the Service Log, newest first,
/// with what was done, what it came to and whether it's been billed. Work
/// done off a route or a visit can be logged here by hand.
struct ClientServiceHistoryView: View {
    let client: Client

    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @State private var gate: ProGate?
    @Query private var records: [ServiceRecord]
    @State private var showingLogWork = false
    @State private var showingBillWork = false
    @State private var showingProof = false

    init(client: Client) {
        self.client = client
        let id = client.id.uuidString
        _records = Query(filter: #Predicate<ServiceRecord> { $0.clientID == id },
                         sort: \.performedAt, order: .reverse)
    }

    /// What Bill Unbilled Work would bill this client (WorkBilling), so the
    /// two never disagree.
    private var unbilledTotal: Double {
        WorkBilling.unbilledWork(in: nil, operatorID: client.operatorID, clientID: client.id.uuidString,
                                 in: modelContext).first?.total ?? 0
    }

    /// This client's jobs that Bill Unbilled Work lists apart, to be priced or
    /// decided on first: with nothing else to bill, the way in to them.
    private var waitsOnOwner: Bool {
        guard records.contains(where: \.hasCrewData) else { return false }
        let id = client.id.uuidString
        return !WorkBilling.jobsAwaitingAPrice(in: nil, operatorID: client.operatorID, clientID: id, in: modelContext).isEmpty
            || !WorkBilling.jobsOnHold(in: nil, operatorID: client.operatorID, clientID: id, in: modelContext).isEmpty
    }

    var body: some View {
        List {
            if records.isEmpty {
                ContentUnavailableView {
                    Label("No Jobs Yet", systemImage: "list.bullet.clipboard")
                } description: {
                    Text("Completed route stops and scheduled visits show up here. Work done any other way can be logged by hand.")
                } actions: {
                    Button("Log Work") { showingLogWork = true }
                        .plowRProminent()
                }
                .listRowBackground(Color.clear)   // the empty state sits on the page
            } else {
                let unbilled = unbilledTotal
                Section {
                    LabeledContent("Jobs", value: "\(records.count)")
                    LabeledContent("Not Billed Yet") {
                        Text(Money.text(unbilled))
                            .foregroundStyle(unbilled > 0 ? PlowRColor.Status.owed.text : PlowRColor.inkSecondary)
                    }
                    if unbilled > 0 || waitsOnOwner {
                        Button {
                            showingBillWork = true
                        } label: {
                            Label("Bill Unbilled Work", systemImage: PlowRSymbol.billWork.name)
                        }
                    }
                    Button {
                        $gate.unless(ProGate.serviceReport(access)) { showingProof = true }
                    } label: {
                        Label("Service Report", systemImage: PlowRSymbol.serviceReport.name)
                    }
                }
                .listRowBackground(PlowRColor.surface)
                // Looked up once for the list, not once a row.
                let invoiceIDs = ServiceLog.invoiceIDs(in: modelContext)
                let contracts = Contracts.all(in: modelContext)
                Section {
                    ForEach(records) { record in
                        let charge = ServiceLog.charge(of: record, contracts: contracts)
                        let status = ServiceLog.billingStatus(
                            of: record, invoiced: invoiceIDs.contains(record.invoiceID),
                            charge: charge)
                        NavigationLink {
                            ServiceRecordDetailView(record: record, client: client)
                        } label: {
                            ServiceRecordRow(record: record, status: status,
                                             charged: ServiceLog.knownTotal(of: status == .covered ? record.lines : charge))
                        }
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }
        }
        .plowRGrouped()
        .navigationTitle("Jobs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingLogWork = true
                } label: {
                    Label("Log Work", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showingLogWork) {
            LogWorkView(client: client)
        }
        .proGateSheet($gate)
        .sheet(isPresented: $showingProof) {
            ProofOfServiceView(client: client)
        }
        .sheet(isPresented: $showingBillWork) {
            BillWorkView(onlyClient: client)
        }
    }
}

/// One job in a Service History list: what it charges (under a contract,
/// its price, or for covered work what the work came to, in grey), and
/// where it stands with billing.
struct ServiceRecordRow: View {
    let record: ServiceRecord
    let status: ServiceLog.BillingStatus
    /// What it charges (ServiceLog.charge), or for covered work came to. nil: a
    /// service on it has no price yet.
    let charged: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(record.performedAt, format: .dateTime.month(.abbreviated).day().year())
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let charged {
                    Text(Money.text(charged))
                        .font(.subheadline)
                        .foregroundStyle(Self.valueIsGrey(record, status: status) ? PlowRColor.inkSecondary : Color.primary)
                }
            }
            Text(Self.servicesSummary(of: record))
                .font(.caption)
                .foregroundStyle(PlowRColor.inkSecondary)
                .lineLimit(2)
            ServiceRecordRowDetails(record: record, status: status)
        }
        .padding(.vertical, 2)
    }

    /// A job's value shows in grey when it isn't charged: not billable, or
    /// covered by a contract, or not priced yet (Service History and the Work Log).
    static func valueIsGrey(_ record: ServiceRecord, status: ServiceLog.BillingStatus) -> Bool {
        !(record.isBillable && status != .covered && status != .needsPrice)
    }

    /// What was done, as a list of the lines' names (Service History and
    /// the Work Log).
    static func servicesSummary(of record: ServiceRecord) -> String {
        let names = record.lines.map(\.name)
        return names.isEmpty ? "No services recorded" : OneTapServices.englishList(names)
    }
}

/// A job row's bottom line: where it stands with billing, its minutes, the
/// time GPS saw on site and its route (Service History and the Work Log).
struct ServiceRecordRowDetails: View {
    let record: ServiceRecord
    let status: ServiceLog.BillingStatus

    var body: some View {
        if let doneBy = record.doneByText {
            Text(doneBy)
                .font(.caption)
                .foregroundStyle(PlowRColor.inkSecondary)
        }
        HStack(spacing: 8) {
            ServiceRecordStatusChip(status: status)
            if record.minutes >= 1 {
                Label("\(Int(record.minutes.rounded())) min", systemImage: "clock")
                    .font(.caption2)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            // How long GPS saw the phone at the job site, when it saw
            // both the arrival and the departure (never a guess).
            if let onSite = ProofOfService.timeOnSite(of: record) {
                Label(ProofOfService.onSiteListText(onSite), systemImage: "mappin.and.ellipse")
                    .font(.caption2)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            if !record.routeName.isEmpty {
                Label(record.routeName, systemImage: "map")
                    .font(.caption2)
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .lineLimit(1)
            }
        }
    }
}

/// Where a job stands with billing (ServiceLog.billingStatus).
struct ServiceRecordStatusChip: View {
    let status: ServiceLog.BillingStatus

    var body: some View {
        let (text, tone): (String, PlowRColor.Status) = switch status {
        case .invoiced: ("Invoiced", .done)
        case .notTracked: ("Billing Not Tracked", .neutral)
        case .onHold: ("On Hold", .owed)
        case .noCharge: ("No Charge", .neutral)
        case .covered: ("Covered by Contract", .scheduled)
        case .needsPrice: ("Needs a Price", .owed)
        case .notBilled: ("Not Billed", .owed)
        }
        StatusChip(text, status: tone)
    }
}
