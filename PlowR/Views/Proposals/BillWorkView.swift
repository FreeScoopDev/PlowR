import SwiftUI
import SwiftData

/// Bill Unbilled Work: pick a period, see each client with work not billed
/// yet, and make one draft invoice per client ticked (WorkBilling). The
/// drafts land in Documents to check and send.
struct BillWorkView: View {
    /// Only this client's work (from their Service History); nil for everyone.
    var onlyClient: Client?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager

    @State private var period: WorkBilling.Period = .everything
    /// Clients unticked: left out of this billing.
    @State private var leftOut: Set<UUID> = []
    /// The work to bill, looked up when the screen opens or the period
    /// changes, not on every tap.
    /// nil until first looked up.
    @State private var works: [WorkBilling.ClientWork]?
    @State private var outcome: WorkBilling.Outcome?
    /// Jobs done with no services recorded: listed apart, never billed.
    @State private var needsServices: [ServiceRecord] = []
    /// Jobs with a helper's service that has no price yet: listed apart too.
    @State private var needsPrice: [ServiceRecord] = []
    /// Jobs that wait for the owner's answer: listed apart too.
    @State private var onHold: [ServiceRecord] = []
    @Query private var allProfiles: [BusinessProfile]
    @Query private var allClients: [Client]

    private func loadWorks() {
        works = WorkBilling.unbilledWork(in: period.range(now: .now), operatorID: authManager.userID,
                                         clientID: onlyClient?.id.uuidString, in: modelContext)
        needsServices = WorkBilling.jobsNeedingServices(in: period.range(now: .now), operatorID: authManager.userID,
                                                        clientID: onlyClient?.id.uuidString, in: modelContext)
        needsPrice = WorkBilling.jobsAwaitingAPrice(in: period.range(now: .now), operatorID: authManager.userID,
                                                    clientID: onlyClient?.id.uuidString, in: modelContext)
        onHold = WorkBilling.jobsOnHold(in: period.range(now: .now), operatorID: authManager.userID,
                                        clientID: onlyClient?.id.uuidString, in: modelContext)
    }

    /// Any of the chosen clients' invoices will charge tax.
    private func chargesTax(_ chosen: [WorkBilling.ClientWork]) -> Bool {
        let profile = BusinessProfiles.current(allProfiles, operatorID: authManager.userID)
        return WorkBilling.chargesTax(chosen, defaultTaxRate: profile?.defaultTaxRate)
    }

    /// A job in a section of its own: opens it.
    private func jobRow(_ record: ServiceRecord) -> some View {
        NavigationLink {
            ServiceRecordDetailView(record: record,
                                    client: allClients.first { $0.id.uuidString == record.clientID })
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(allClients.first { $0.id.uuidString == record.clientID }?.name ?? "Job")
                    .font(.subheadline.weight(.semibold))
                Text(WorkBilling.day(record.performedAt, now: .now))
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
        }
    }

    /// Jobs a helper's service on which has no price: each opens the job, to
    /// set it.
    @ViewBuilder private var needsPriceSection: some View {
        if !needsPrice.isEmpty {
            Section {
                ForEach(needsPrice) { jobRow($0) }
            } header: {
                Text(needsPrice.count == 1 ? "1 Job Needs a Price" : "\(needsPrice.count) Jobs Need a Price")
                    .foregroundStyle(PlowRColor.Status.owed.text)
            } footer: {
                SectionNote("Open each to set its price. They aren't in the total.")
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    /// Jobs on hold: each opens the job, whose page says why and has the choice.
    @ViewBuilder private var onHoldSection: some View {
        if !onHold.isEmpty {
            Section {
                ForEach(onHold) { jobRow($0) }
            } header: {
                Text(onHold.count == 1 ? "1 Job On Hold" : "\(onHold.count) Jobs On Hold")
                    .foregroundStyle(PlowRColor.Status.owed.text)
            } footer: {
                SectionNote(verbatim: onHold.count == 1 ? "Open it to choose whether to bill it."
                    : "Open each to choose whether to bill it.")
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    /// "N jobs need services": each opens the job, to record what was done.
    @ViewBuilder private var needsServicesSection: some View {
        if !needsServices.isEmpty {
            Section {
                ForEach(needsServices) { jobRow($0) }
            } header: {
                Text(needsServices.count == 1 ? "1 Job Needs Services" : "\(needsServices.count) Jobs Need Services")
                    .foregroundStyle(PlowRColor.Status.owed.text)
            } footer: {
                SectionNote("Done, with nothing recorded, so there's nothing to bill. Open each to record its services.")
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    // PlowR Pro: read only, this editor shows why instead (EditsNeedPro).
    var body: some View { editor.editsNeedPro() }

    @ViewBuilder private var editor: some View {
        let works = works ?? []
        let chosen = works.filter { !leftOut.contains($0.id) }
        let total = WorkBilling.total(of: chosen)
        NavigationStack {
            List {
                Section {
                    Picker("Period", selection: $period) {
                        ForEach(WorkBilling.Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                .listRowBackground(PlowRColor.surface)

                if self.works == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                } else if works.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing to Bill", systemImage: "checkmark.seal")
                    } description: {
                        Text("No work in this period is waiting to be billed. Jobs come from completed stops and visits, and from Log Work.")
                    }
                    .listRowBackground(Color.clear)   // the empty state sits on the page
                    needsPriceSection
                    onHoldSection
                    needsServicesSection
                } else {
                    Section {
                        ForEach(works) { work in
                            clientRow(work, isOn: !leftOut.contains(work.id))
                        }
                    } footer: {
                        SectionNote("One draft invoice per client ticked, a line per service done with its day. Check and send them from Documents.")
                    }
                    .listRowBackground(PlowRColor.surface)
                    needsPriceSection
                    onHoldSection
                    needsServicesSection
                }
            }
            .plowRGrouped()
            .navigationTitle(onlyClient.map { "Bill \($0.name)" } ?? "Bill Unbilled Work")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !works.isEmpty {
                    Button {
                        // Billed as it is now: what was billed or deleted
                        // meanwhile is left out (WorkBilling.invoice re-checks).
                        outcome = WorkBilling.invoiceAll(chosen, operatorID: authManager.userID, in: modelContext)
                        if let outcome { PlowRTips.billed(outcome) }
                        loadWorks()
                    } label: {
                        Text(WorkBilling.createTitle(count: chosen.count, total: total,
                                                     beforeTax: chargesTax(chosen)))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plowRAction)
                    .disabled(chosen.isEmpty)
                    .padding()
                    .background(.bar)
                }
            }
            .task(id: period) { loadWorks() }
            // Back from a job opened to record its services: list it afresh.
            .onAppear { if self.works != nil { loadWorks() } }
            .alert(outcome?.stoppedShort == true ? "Not All Invoices Were Made"
                   : outcome?.invoices.isEmpty == true ? "Nothing Left to Bill" : "Draft Invoices Created",
                   isPresented: Binding(get: { outcome != nil }, set: { if !$0 { outcome = nil } })) {
                Button("OK") { if outcome?.stoppedShort != true { dismiss() } }
            } message: {
                let count = outcome?.invoices.count ?? 0
                let made = "\(count) draft invoice\(count == 1 ? " is" : "s are") in Documents, ready to check and send."
                Text(outcome?.stoppedShort == true
                     ? made + " The next couldn't be saved; the work left is still listed to try again."
                     : count == 0 ? "That work was billed or removed meanwhile." : made)
            }
        }
    }

    private func clientRow(_ work: WorkBilling.ClientWork, isOn: Bool) -> some View {
        Button {
            if isOn { leftOut.insert(work.id) } else { leftOut.remove(work.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isOn ? Color.accentColor : PlowRColor.inkSecondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(work.client.name).font(.subheadline.weight(.semibold))
                    Text("\(work.records.count) job\(work.records.count == 1 ? "" : "s") · since "
                         + (work.records.first.map { WorkBilling.day($0.performedAt, now: .now) } ?? ""))
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                    if case let unpriced = work.jobsNeedingAPrice, unpriced > 0 {
                        Text(unpriced == 1 ? "1 job has a service at $0: set its price on the job's page (All Jobs)"
                                           : "\(unpriced) jobs have a service at $0: set their price on each job's page (All Jobs)")
                            .font(.caption)
                            .foregroundStyle(PlowRColor.Status.owed.text)
                    }
                }
                Spacer()
                Text(Money.text(work.total))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
