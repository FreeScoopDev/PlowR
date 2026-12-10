import SwiftUI
import SwiftData

/// Home → Expenses: money spent (fuel, materials, equipment and repairs)
/// and the mileage log, by month, for tax time, under a summary of a
/// period (ExpenseSummary). Viewing (the summary too) and deleting are
/// never gated; adding asks ProGate.edit, so only a read-only plan is
/// stopped. Settings → Export Data has both as spreadsheets.
struct ExpensesView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case expenses = "Expenses"
        case mileage = "Mileage"
        var id: String { rawValue }
    }

    /// What the sheet is editing.
    enum Editor: Identifiable {
        case newExpense, newTrip
        case expense(Expense)
        case trip(MileageEntry)

        var id: String {
            switch self {
            case .newExpense: "newExpense"
            case .newTrip: "newTrip"
            case .expense(let expense): "expense-\(expense.id)"
            case .trip(let entry): "trip-\(entry.id)"
            }
        }
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Environment(\.access) private var access
    @Query private var allExpenses: [Expense]
    @Query private var allTrips: [MileageEntry]
    @Query private var allProposals: [Proposal]
    @Query private var profiles: [BusinessProfile]
    @AppStorage("expenseSummaryPeriod") private var summaryPeriodRaw = ExpenseSummary.Period.thisMonth.rawValue

    @State private var tab: Tab = .expenses
    @State private var editor: Editor?
    @State private var gate: ProGate?
    @State private var expenseToDelete: Expense?
    @State private var tripToDelete: MileageEntry?

    private var operatorID: String { authManager.userID }
    private var myExpenses: [Expense] { allExpenses.filter { $0.operatorID == operatorID } }
    private var myTrips: [MileageEntry] { allTrips.filter { $0.operatorID == operatorID } }
    private var distanceUnit: DistanceUnit { DistanceUnit.default(for: .current) }

    var body: some View {
        List {
            if !myExpenses.isEmpty || !myTrips.isEmpty {
                summarySections
            }
            Section {
                Picker("Show", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets())
            }
            .listRowBackground(Color.clear)

            switch tab {
            case .expenses: expenseSections
            case .mileage: tripSections
            }
            // In the list, below the picker, so the picker stays usable.
            if tab == .expenses ? myExpenses.isEmpty : myTrips.isEmpty {
                Section { emptyState }
                    .listRowBackground(Color.clear)
            }
        }
        .plowRGrouped()
        .navigationTitle("Expenses")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HelpToolbarButton(screen: .home)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { add(.newExpense) } label: {
                        Label("Add Expense", systemImage: PlowRSymbol.expense.name)
                    }
                    Button { add(.newTrip) } label: {
                        Label("Log Mileage", systemImage: PlowRSymbol.mileage.name)
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        .sheet(item: $editor) { editor in
            switch editor {
            case .newExpense: ExpenseEditView(operatorID: operatorID)
            case .newTrip: MileageEditView(operatorID: operatorID)
            case .expense(let expense): ExpenseEditView(editing: expense, operatorID: operatorID)
            case .trip(let entry): MileageEditView(editing: entry, operatorID: operatorID)
            }
        }
        .proGateSheet($gate)
        .confirmationDialog(expenseToDelete.map { Expenses.deleteTitle(for: $0) } ?? "",
                            isPresented: Binding(get: { expenseToDelete != nil },
                                                 set: { if !$0 { expenseToDelete = nil } }),
                            titleVisibility: .visible, presenting: expenseToDelete) { expense in
            Button("Delete Expense", role: .destructive) { delete(expense) }
            Button("Cancel", role: .cancel) { }
        } message: { _ in
            Text("This can't be undone.")
        }
        .confirmationDialog(tripToDelete.map { Mileage.deleteTitle(for: $0) } ?? "",
                            isPresented: Binding(get: { tripToDelete != nil },
                                                 set: { if !$0 { tripToDelete = nil } }),
                            titleVisibility: .visible, presenting: tripToDelete) { entry in
            Button("Delete Trip", role: .destructive) { delete(entry) }
            Button("Cancel", role: .cancel) { }
        } message: { _ in
            Text("This can't be undone.")
        }
    }

    // MARK: - Summary

    /// Season Starts, 1–12, or 0 when not set.
    private var seasonStartMonth: Int {
        BusinessProfiles.current(profiles, operatorID: operatorID).map { BusinessProfiles.seasonStartMonth($0) } ?? 0
    }

    /// The period chosen, or its stand-in when the menu no longer offers it.
    private var summaryPeriod: ExpenseSummary.Period {
        (ExpenseSummary.Period(rawValue: summaryPeriodRaw) ?? .thisMonth).available(seasonStartMonth: seasonStartMonth)
    }

    private var summary: ExpenseSummary.Figures {
        ExpenseSummary.figures(expenses: allExpenses, mileage: allTrips, documents: allProposals,
                               operatorID: operatorID,
                               period: summaryPeriod.interval(now: .now, seasonStartMonth: seasonStartMonth),
                               unit: distanceUnit)
    }

    @ViewBuilder private var summarySections: some View {
        let figures = summary
        Section {
            StatTileRow {
                StatTile(value: Money.whole(figures.income), label: "Income",
                         status: figures.income > 0 ? .done : nil)
                StatTile(value: Money.whole(figures.spent), label: "Spent")
                // A loss is red; a zero has no status.
                StatTile(value: Money.whole(figures.net), label: "Net before tax",
                         status: figures.net < 0 ? .overdue : nil)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
        } header: {
            HStack {
                Text("Summary")
                    .foregroundStyle(PlowRColor.inkSecondary)
                Spacer()
                Menu {
                    Picker("Period", selection: Binding(get: { summaryPeriod },
                                                        set: { summaryPeriodRaw = $0.rawValue })) {
                        ForEach(ExpenseSummary.Period.choices(seasonStartMonth: seasonStartMonth)) { period in
                            Text(period.title).tag(period)
                        }
                    }
                } label: {
                    Label(summaryPeriod.title, systemImage: PlowRSymbol.menuChoice.name)
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline)
                }
                .textCase(nil)
                .accessibilityLabel("Period: \(summaryPeriod.title)")
            }
        }
        .listRowBackground(PlowRColor.surface)

        Section {
            ForEach(figures.byCategory, id: \.category) { row in
                LabeledContent {
                    Text(Money.text(row.amount))
                        .font(PlowRFont.number)
                        .foregroundStyle(PlowRColor.ink)
                } label: {
                    Label(row.category.title, systemImage: row.category.symbol.name)
                        .foregroundStyle(PlowRColor.ink)
                }
            }
            if figures.salesTax > 0 {
                LabeledContent {
                    Text(Money.text(figures.salesTax))
                        .font(PlowRFont.number)
                        .foregroundStyle(PlowRColor.ink)
                } label: {
                    Label("Sales tax collected", systemImage: PlowRSymbol.salesTax.name)
                        .foregroundStyle(PlowRColor.ink)
                }
            }
            LabeledContent {
                Text(Mileage.text(figures.distance, unit: distanceUnit))
                    .font(PlowRFont.number)
                    .foregroundStyle(PlowRColor.ink)
            } label: {
                Label("Distance", systemImage: PlowRSymbol.mileage.name)
                    .foregroundStyle(PlowRColor.ink)
            }
            if seasonStartMonth == 0 {
                NavigationLink { BusinessProfileView() } label: {
                    Text("See season totals: set Season Starts in Business Profile.")
                        .font(.footnote)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
        } footer: {
            SectionNote("Income is money received in the period, sales tax included. Net before tax is Income less the sales tax collected and what you spent. Not tax advice.")
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Expenses

    @ViewBuilder private var expenseSections: some View {
        ForEach(Expenses.byMonth(myExpenses, date: \.date, made: \.createdAt), id: \.month) { group in
            Section {
                ForEach(group.items) { expense in
                    Button { editor = .expense(expense) } label: { expenseRow(expense) }
                        .swipeActions(edge: .trailing) {
                            // Not role: .destructive, which slides the row away
                            // before the confirmation is answered.
                            Button { expenseToDelete = expense } label: {
                                Label("Delete", systemImage: PlowRSymbol.delete.name)
                            }
                            .tint(.red)
                        }
                }
            } header: {
                monthHeader(group.month, total: Money.text(Expenses.total(group.items)))
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    private func expenseRow(_ expense: Expense) -> some View {
        HStack(spacing: PlowRLayout.space3) {
            IconRow {
                IconBadge(systemImage: expense.category.symbol.name, size: 32)
            } content: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Expenses.name(of: expense))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.ink)
                    HStack(spacing: PlowRLayout.space1) {
                        // Read from the receipt's time, so the list never
                        // loads the photos (Expense.hasReceipt).
                        if expense.hasReceipt {
                            Image(systemName: PlowRSymbol.receiptPhoto.name)
                                .accessibilityLabel("Receipt")
                        }
                        Text(detail(date: expense.date, clientName: expense.clientName, routeName: expense.routeName))
                    }
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
            Spacer(minLength: PlowRLayout.space2)
            Text(Money.text(expense.amount))
                .font(PlowRFont.number)
                .foregroundStyle(PlowRColor.ink)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    // MARK: - Mileage

    @ViewBuilder private var tripSections: some View {
        ForEach(Expenses.byMonth(myTrips, date: \.date, made: \.createdAt), id: \.month) { group in
            Section {
                ForEach(group.items) { entry in
                    Button { editor = .trip(entry) } label: { tripRow(entry) }
                        .swipeActions(edge: .trailing) {
                            Button { tripToDelete = entry } label: {
                                Label("Delete", systemImage: PlowRSymbol.delete.name)
                            }
                            .tint(.red)
                        }
                }
            } header: {
                monthHeader(group.month,
                            total: Mileage.text(Mileage.total(group.items, in: distanceUnit), unit: distanceUnit))
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    private func tripRow(_ entry: MileageEntry) -> some View {
        HStack(spacing: PlowRLayout.space3) {
            IconRow {
                IconBadge(systemImage: PlowRSymbol.mileage.name, size: 32)
            } content: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.purpose.isEmpty ? "Trip" : entry.purpose)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.ink)
                    Text(detail(date: entry.date, clientName: entry.clientName, routeName: entry.routeName))
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
            Spacer(minLength: PlowRLayout.space2)
            Text(Mileage.text(entry.distance, unit: entry.unit))
                .font(PlowRFont.number)
                .foregroundStyle(PlowRColor.ink)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    // MARK: - Shared

    /// "Nov 24 · Main Street Route": the day, then the route or the client.
    private func detail(date: Date, clientName: String, routeName: String) -> String {
        let day = date.formatted(.dateTime.month(.abbreviated).day())
        let link = [routeName, clientName].filter { !$0.isEmpty }.joined(separator: " · ")
        return link.isEmpty ? day : "\(day) · \(link)"
    }

    private func monthHeader(_ month: Date, total: String) -> some View {
        HStack {
            Text(Expenses.monthTitle(month))
            Spacer()
            Text(total)
        }
        .foregroundStyle(PlowRColor.inkSecondary)
    }

    @ViewBuilder private var emptyState: some View {
        switch tab {
        case .expenses:
            ContentUnavailableView {
                Label("No Expenses Yet", systemImage: PlowRSymbol.expense.name)
            } description: {
                Text("Log fuel, materials, equipment and repairs as you buy them. Export them for tax time from Settings → Export Data.")
            } actions: {
                Button("Add Expense") { add(.newExpense) }
                    .plowRProminent()
            }
        case .mileage:
            ContentUnavailableView {
                Label("No Mileage Yet", systemImage: PlowRSymbol.mileage.name)
            } description: {
                Text("Log the distance and purpose of each business trip. PlowR doesn't track mileage by GPS.")
            } actions: {
                Button("Log Mileage") { add(.newTrip) }
                    .plowRProminent()
            }
        }
    }

    private func add(_ new: Editor) {
        $gate.unless(ProGate.edit(access)) { editor = new }
    }

    private func delete(_ expense: Expense) {
        modelContext.delete(expense)
        try? modelContext.save()
    }

    private func delete(_ entry: MileageEntry) {
        modelContext.delete(entry)
        try? modelContext.save()
    }
}
