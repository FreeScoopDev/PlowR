import SwiftUI
import SwiftData
import TipKit
import UIKit
import CoreLocation

struct ScheduleView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(ActiveRouteStore.self) private var activeRoute
    @Environment(\.access) private var access
    /// Delete, Skip and Complete offer Undo; a delete waits out its window.
    @Environment(UndoCenter.self) private var undoCenter
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var allRoutes: [PlowRoute]
    @State private var gate: ProGate?
    @State private var startQuestion: RouteStart?
    /// Create Route's tip, above a busy day.
    @State private var dayTips = TipGroup(.firstAvailable) { RouteFromDayTip() }
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ScheduledVisit.scheduledDate) private var allVisits: [ScheduledVisit]
    @Query private var allClients: [Client]
    /// For which visits are invoiced: a document made, deleted or turned into
    /// an invoice redraws the rows.
    @Query private var allDocuments: [Proposal]

    @State private var selectedDate = Date()
    @State private var showingAddVisit = false
    /// A tapped visit: its sheet (VisitSheet), with Record Services, Complete
    /// and Complete & Invoice. Edit Visit is there.
    @State private var visitToOpen: ScheduledVisit?
    @State private var invoicingVisit: ScheduledVisit?
    /// Delete was swiped: asked first (VisitDeletion).
    @State private var visitToDelete: ScheduledVisit?
    @State private var showingRouteCreated = false
    @State private var createdRouteName = ""
    /// The route Create Route just made, for Open Route and Start Route.
    @State private var createdRoute: PlowRoute?
    /// Open Route: its page, pushed here.
    @State private var openedRoute: PlowRoute?
    /// Open Route or Start Route, tapped in the alert: done once it has
    /// closed. Starting while it closed dropped the route screen (simulator).
    @State private var afterRouteCreated: (() -> Void)?
    /// Scheduled visits left off the new route because their client is inactive.
    @State private var skippedInactiveVisits = 0
    /// Past Due shows its first few; Show All opens the rest in place.
    @State private var showingAllPastDue = false
    /// Bumped by Home's "+ N more": show today (MainTabView).
    var todayRequests = 0

    // MARK: - Computed Properties

    /// Every visit but those a delete is holding back for its Undo
    /// (UndoCenter): the day, Past Due, Upcoming and the calendar's dots.
    private var liveVisits: [ScheduledVisit] {
        allVisits.filter { !undoCenter.isPendingDeletion($0) }
    }

    private var myVisits: [ScheduledVisit] {
        liveVisits.filter { $0.operatorID == authManager.userID }
    }

    private var visitsForSelectedDate: [ScheduledVisit] {
        myVisits
            .filter { Calendar.current.isDate($0.scheduledDate, inSameDayAs: selectedDate) }
            .sorted { $0.scheduledDate < $1.scheduledDate }
    }

    /// The chosen day's scheduled client visits, what Create Route turns into stops.
    private var scheduledClientVisits: [ScheduledVisit] {
        visitsForSelectedDate.filter { $0.status == .scheduled && !$0.clientID.isEmpty }
    }

    /// For Create Route's tip: the day's visits, or 0 when Create Route would
    /// open the paywall.
    private var routeFromDayCount: Int {
        PlowRTips.routeFromDayCount(scheduledClientVisits.count, access: access, routes: allRoutes,
                                    operatorID: authManager.userID)
    }

    private var overduePending: [ScheduledVisit] {
        let now = Date.now
        return myVisits.filter { PastDueList.isPastDue($0, now: now) }
    }

    // Next 5 scheduled visits after the selected day
    private var upcomingVisits: [ScheduledVisit] {
        guard let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: selectedDate) else { return [] }
        let start = Calendar.current.startOfDay(for: nextDay)
        return myVisits
            .filter { $0.status == .scheduled && $0.scheduledDate >= start }
            .prefix(5)
            .map { $0 }
    }

    /// The visits on screen (the day's and Upcoming's) that are invoiced, by
    /// the rule their sheet goes by (ServiceLog.invoicedVisitIDs). Worked out
    /// once per redraw, in `body`, and handed to the rows.
    private var invoicedVisitIDs: Set<UUID> {
        let shown = visitsForSelectedDate + upcomingVisits
        return ServiceLog.invoicedVisitIDs(
            shown, invoiceIDs: ServiceLog.invoiceIDs(of: allDocuments),
            records: ServiceLog.visitRecords(of: shown, in: modelContext))
    }

    private var visitDateStrings: Set<String> {
        var strings = Set<String>()
        let cal = Calendar.current
        for visit in myVisits {
            let comps = cal.dateComponents([.year, .month, .day], from: visit.scheduledDate)
            if let y = comps.year, let m = comps.month, let d = comps.day {
                strings.insert(String(format: "%04d-%02d-%02d", y, m, d))
            }
        }
        return strings
    }

    private func clientForVisit(_ visit: ScheduledVisit) -> Client? {
        allClients.first { $0.id.uuidString == visit.clientID && $0.operatorID == authManager.userID }
    }

    // MARK: - Body

    var body: some View {
        let invoiced = invoicedVisitIDs
        NavigationStack {
            List {
                weatherSection
                calendarSection
                if Calendar.current.isDateInToday(selectedDate) { overdueSection }
                if let tip = dayTips.currentTip {
                    Section {
                        TipView(tip)
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                daySection(invoiced: invoiced)
                if !upcomingVisits.isEmpty { upcomingSection(invoiced: invoiced) }
            }
            .plowRGrouped()
            .listStyle(.insetGrouped)
            // Create Route's tip waits for a day with a few visits.
            .onChange(of: routeFromDayCount, initial: true) { _, count in
                PlowRTips.update { PlowRTips.dayVisitCount = count }
            }
            // Back from another tab or a visit: onChange doesn't fire again.
            .onAppear { PlowRTips.update { PlowRTips.dayVisitCount = routeFromDayCount } }
            .onDisappear { PlowRTips.update { PlowRTips.dayVisitCount = 0 } }
            .navigationTitle("Schedule")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingAddVisit = true } label: {
                        Label("Schedule Visit", systemImage: "plus")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HelpToolbarButton(screen: .schedule)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Today") { selectedDate = Date() }
                        .font(.subheadline)
                }
            }
            // Search and Settings, as on every tab.
            .tabToolbar()
            .onChange(of: todayRequests) { selectedDate = Date() }
            .proGateSheet($gate)
            .asksBeforeRouteStart($startQuestion)
            .sheet(isPresented: $showingAddVisit) {
                AddVisitView(initialDate: selectedDate)
            }
            .sheet(item: $visitToOpen) { visit in
                VisitSheet(visit: visit)
            }
            .sheet(item: $invoicingVisit) { visit in
                if let client = clientForVisit(visit) {
                    NavigationStack {
                        ProposalBuilderView(
                            client: client,
                            isInvoiceMode: true,
                            linkedVisitID: visit.id.uuidString,
                            afterHoursMultiplier: visit.priceMultiplier
                        )
                    }
                }
            }
            .confirmationDialog(visitToDelete.map { VisitDeletion.title(for: $0) } ?? "",
                                isPresented: Binding(get: { visitToDelete != nil },
                                                     set: { if !$0 { visitToDelete = nil } }),
                                titleVisibility: .visible, presenting: visitToDelete) { visit in
                deleteButtons(for: visit)
            } message: { visit in
                Text(VisitDeletion.message(for: visit, among: liveVisits))
            }
            .alert(createdRouteName.isEmpty ? "No Route Created" : "Route Created", isPresented: $showingRouteCreated) {
                if let route = createdRoute {
                    Button("Open Route") { afterRouteCreated = { openedRoute = route } }
                    if offersStart(route) {
                        Button(todaysRun(of: route).startTitle) { afterRouteCreated = { if offersStart(route) { start(route) } } }
                    }
                    Button("Done", role: .cancel) { }
                } else {
                    Button("OK", role: .cancel) { }
                }
            } message: {
                Text(routeCreatedMessage)
            }
            .task(id: showingRouteCreated) {
                guard !showingRouteCreated, let action = afterRouteCreated else { return }
                afterRouteCreated = nil
                // An alert has no dismiss callback: wait out its closing.
                // Cancelled (view gone, alert shown again): do nothing.
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                action()
            }
            .navigationDestination(item: $openedRoute) { route in
                RouteDetailView(route: route)
            }
        }
    }

    // MARK: - Weather Section

    @ViewBuilder
    private var weatherSection: some View {
        // The service area's weather (WeatherStore), as on Home: the
        // Schedule no longer fetches its own, or asks for location.
        let store = WeatherStore.shared
        let area = store.serviceArea(for: authManager.userID)
        if let status = store.status(for: area) {
            Section {
                WeatherBannerRow(status: status, freshness: store.freshnessText(for: area)) {
                    Task { await WeatherRefresh.shared.refreshServiceArea(force: true) }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                // WeatherKit's attribution goes wherever its weather shows.
                if case .shown = status {
                    WeatherAttribution()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    // MARK: - Calendar Section

    private var calendarSection: some View {
        Section {
            CalendarDotView(selectedDate: $selectedDate, visitDateStrings: visitDateStrings, onLongPress: {
                showingAddVisit = true
            })
            // The month grid lays out for a phone-width page. Given a whole iPad
            // row it drew the neighbouring months beside it, overlapping.
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Day Section

    private func daySection(invoiced: Set<UUID>) -> some View {
        Section {
            if visitsForSelectedDate.isEmpty {
                Label("Nothing scheduled", systemImage: "calendar.badge.minus")
                    .font(.subheadline)
                    .foregroundStyle(PlowRColor.inkSecondary)
                // Opens on this day, as a long press on the day does.
                Button { showingAddVisit = true } label: {
                    Label("Schedule Visit", systemImage: "calendar.badge.plus")
                        .frame(minHeight: PlowRLayout.minTapTarget)
                }
            } else {
                ForEach(visitsForSelectedDate) { visit in
                    let isInvoiced = invoiced.contains(visit.id)
                    // A button, so VoiceOver says it opens; looks as before.
                    // Opens the visit's sheet (VisitSheet).
                    Button { visitToOpen = visit } label: {
                        visitRow(visit, isInvoiced: isInvoiced)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .visitRowAccessibility(visit, status: statusText(visit, isInvoiced: isInvoiced))
                        .swipeActions(edge: .leading) {
                            if visit.status == .scheduled {
                                Button { $gate.unless(ProGate.edit(access)) { markComplete(visit) } } label: {
                                    Label("Complete", systemImage: PlowRSymbol.complete.name)
                                }
                                .tint(PlowRColor.Status.done.solid)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            // Not role: .destructive, which slides the row away
                            // before the confirmation is answered. Red as the
                            // system's own Delete: a delete isn't a status.
                            Button {
                                visitToDelete = visit
                            } label: {
                                Label("Delete", systemImage: PlowRSymbol.delete.name)
                            }
                            .tint(.red)
                            if visit.status == .scheduled {
                                Button {
                                    $gate.unless(ProGate.edit(access)) {
                                        undoCenter.skip(visit)
                                        Haptics.selection()
                                    }
                                } label: {
                                    Label("Skip", systemImage: PlowRSymbol.skip.name)
                                }
                                .tint(PlowRColor.Status.owed.solid)
                            }
                            // Not when its work is already on an invoice (Bill
                            // Unbilled Work, Record Services).
                            if !isInvoiced {
                                Button { invoicingVisit = visit } label: {
                                    Label("Invoice", systemImage: "doc.badge.plus")
                                }
                                .tint(PlowRColor.Status.scheduled.solid)
                            }
                        }
                }
            }
        } header: {
            // At accessibility sizes the day and Create Route stack: side by
            // side they were squeezed to one letter a line.
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlowRLayout.space2))
                                          : AnyLayout(HStackLayout())) {
                Label(selectedDate.formatted(.dateTime.weekday(.wide).month(.wide).day()), systemImage: "calendar")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PlowRColor.ink)
                    .textCase(nil)
                if !typeSize.isAccessibilitySize { Spacer() }
                if !scheduledClientVisits.isEmpty {
                    Button {
                        $gate.unless(ProGate.createRoute(access, routes: allRoutes, operatorID: authManager.userID)) {
                            createRouteFromSchedule()
                        }
                    } label: {
                        Label("Create Route", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.caption.weight(.semibold))
                            .textCase(nil)
                    }
                }
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Overdue Section

    @ViewBuilder
    private var overdueSection: some View {
        let overdue = overduePending.filter {
            !Calendar.current.isDate($0.scheduledDate, inSameDayAs: selectedDate)
        }
        if !overdue.isEmpty {
            Section {
                let now = Date.now
                ForEach(PastDueList.shown(overdue, showingAll: showingAllPastDue)) { visit in
                    pastDueRow(visit, asking: PastDueList.asksIfItHappened(visit, now: now))
                }
                let hidden = PastDueList.hiddenCount(overdue, showingAll: showingAllPastDue)
                if hidden > 0 {
                    Button("Show All \(overdue.count)") { showingAllPastDue = true }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: PlowRLayout.minTapTarget)
                }
            } header: {
                // Styled as the day and Upcoming headers on this screen.
                Label("\(overdue.count) Past Due", systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PlowRColor.Status.owed.text)
                    .textCase(nil)
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    /// A past-due visit: the row opens its sheet; beside it, Complete. A
    /// visit `PastDueList.askAfterDays` or more days late asks "Did this
    /// happen?" under its name instead: Done completes it, taking a route's
    /// job already on file for that day rather than recording a second one;
    /// Didn't Happen skips it. Both offer Undo, as Complete and Skip do.
    private func pastDueRow(_ visit: ScheduledVisit, asking: Bool) -> some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
            HStack(spacing: 10) {
                // Siblings, not nested: each button takes its own taps.
                Button { visitToOpen = visit } label: {
                    HStack(spacing: 10) {
                        Circle().fill(PlowRColor.Status.owed.fill).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(visit.clientName).font(.subheadline.weight(.medium))
                            Text(visit.scheduledDate, style: .date)
                                .font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: PlowRLayout.minTapTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .visitRowAccessibility(visit)
                if !asking {
                    // Small to look at, a 44 pt square to tap (gloves).
                    Button("Complete") { $gate.unless(ProGate.edit(access)) { markComplete(visit) } }
                        .buttonStyle(.plowRRowAction(.done))
                        .accessibilityLabel("Complete \(visit.clientName)")
                }
            }
            if asking {
                Text("Did this happen?")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .padding(.leading, 18)
                // At accessibility sizes the two stack: side by side they squeezed.
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                              : AnyLayout(HStackLayout(spacing: PlowRLayout.space2))) {
                    Button("Done") { $gate.unless(ProGate.edit(access)) { markDone(visit) } }
                        .buttonStyle(.plowRRowAction(.done))
                        .accessibilityLabel("Done: \(visit.clientName)'s visit happened")
                    Button("Didn't Happen") {
                        $gate.unless(ProGate.edit(access)) {
                            undoCenter.skip(visit)
                            Haptics.selection()
                        }
                    }
                    .buttonStyle(.plowRRowAction(.owed))
                    .accessibilityLabel("\(visit.clientName)'s visit didn't happen")
                }
            }
        }
    }

    // MARK: - Upcoming Section

    private func upcomingSection(invoiced: Set<UUID>) -> some View {
        Section {
            ForEach(upcomingVisits) { visit in
                upcomingVisitRow(visit, isInvoiced: invoiced.contains(visit.id))
            }
        } header: {
            Label("Upcoming", systemImage: "calendar.badge.clock")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PlowRColor.ink)
                .textCase(nil)
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Row Views

    private func visitRow(_ visit: ScheduledVisit, isInvoiced: Bool) -> some View {
        // At accessibility sizes the status chips go under the details: beside
        // them the client's name was squeezed to one letter a line.
        let stacked = typeSize.isAccessibilitySize
        return HStack(spacing: 12) {
            AccentBar(status: visit.status.chipStatus)

            (stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlowRLayout.space2))
                     : AnyLayout(HStackLayout(spacing: 12))) {
            VStack(alignment: .leading, spacing: 3) {
                Text(visit.clientName)
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 6) {
                    Text(visit.scheduledDate, style: .time)
                        .font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                    if visit.estimatedMinutes > 0 {
                        Text("· \(visit.estimatedMinutes) min est.")
                            .font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                    }
                    if visit.isRecurring {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.caption2).foregroundStyle(PlowRColor.brand)
                    }
                }
                if !visit.notes.isEmpty {
                    Text(visit.notes)
                        .font(.caption).foregroundStyle(PlowRColor.inkSecondary).lineLimit(1)
                }
            }

            if !stacked { Spacer() }

            VStack(alignment: stacked ? .leading : .trailing, spacing: 4) {
                StatusChip(visit.status.rawValue, systemImage: visit.status.systemImage,
                           status: visit.status.chipStatus)
                if isInvoiced {
                    InvoicedChip()
                }
                if visit.isAfterHours {
                    AfterHoursChip()
                }
            }
            }
        }
        .padding(.vertical, 4)
    }

    /// Opens the visit's sheet, as every visit row does.
    private func upcomingVisitRow(_ visit: ScheduledVisit, isInvoiced: Bool) -> some View {
        Button {
            visitToOpen = visit
        } label: {
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlowRLayout.space2))
                                          : AnyLayout(HStackLayout(spacing: 12))) {
                VStack(spacing: 1) {
                    Text(visit.scheduledDate.formatted(.dateTime.month(.abbreviated)))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PlowRColor.inkSecondary)
                    Text(visit.scheduledDate.formatted(.dateTime.day()))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(PlowRColor.brand)
                }
                .frame(minWidth: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text(visit.clientName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 4) {
                        Text(visit.scheduledDate, style: .time)
                            .font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                        if visit.estimatedMinutes > 0 {
                            Text("· \(visit.estimatedMinutes) min")
                                .font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                        }
                        if visit.isRecurring {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption2).foregroundStyle(PlowRColor.brand)
                        }
                    }
                }

                if !typeSize.isAccessibilitySize { Spacer() }

                if isInvoiced {
                    Image(systemName: PlowRSymbol.document.name)
                        .font(.caption2)
                        .foregroundStyle(PlowRColor.Status.done.text)
                }

                if !typeSize.isAccessibilitySize {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The icon has no words of its own.
        .visitRowAccessibility(visit, status: isInvoiced ? "Invoiced" : nil)
    }

    /// The day list row's chips, as VoiceOver's value for the row.
    private func statusText(_ visit: ScheduledVisit, isInvoiced: Bool) -> String {
        var parts = [visit.status.rawValue]
        if isInvoiced { parts.append("Invoiced") }
        if visit.isAfterHours { parts.append("After Hours") }
        return parts.joined(separator: ", ")
    }

    // MARK: - Actions

    private func createRouteFromSchedule() {
        let dateLabel = selectedDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let name = "Route – \(dateLabel)"
        let scheduled = visitsForSelectedDate.filter { $0.status == .scheduled }
        // Inactive clients are hidden from route building, even with a visit
        // still scheduled from before they were marked inactive.
        let (stops, skipped) = Client.routeStops(for: scheduled, from: allClients, operatorID: authManager.userID)
        skippedInactiveVisits = skipped
        // No stops left: say why instead of saving an empty route.
        guard !stops.isEmpty else {
            createdRouteName = ""
            createdRoute = nil
            showingRouteCreated = true
            return
        }
        let route = PlowRoute(name: name, operatorID: authManager.userID)
        modelContext.insert(route)
        for (order, entry) in stops.enumerated() {
            // At the visit's place: the client's own address or a property.
            let stop = RouteStop(order: order, client: entry.client, place: entry.place)
            stop.route = route
            modelContext.insert(stop)
        }
        createdRouteName = name
        createdRoute = route
        showingRouteCreated = true
        PlowRTips.done(RouteFromDayTip(), RouteFromDayTip.routeMade)
        Haptics.success()
    }

    /// The run the route's page would start today (TodaysRun.opening):
    /// stops marked below their trigger today left out.
    private func todaysRun(of route: PlowRoute) -> TodaysRun {
        let checks = (try? modelContext.fetch(FetchDescriptor<TriggerCheck>())) ?? []
        return TodaysRun.opening(route, on: .now, checks: checks)
    }

    /// Start Route, after Create Route: a route for today, nothing running
    /// (RouteFromDay.offersStart).
    private func offersStart(_ route: PlowRoute) -> Bool {
        RouteFromDay.offersStart(day: selectedDate, now: .now, routeRunning: activeRoute.isActive,
                                 stopsToRun: todaysRun(of: route).stops.count)
    }

    /// As the route page's Start: PlowR Pro's check, then the store, which
    /// opens the route screen (and its location prompt).
    private func start(_ route: PlowRoute) {
        $gate.unless(ProGate.startRoute(route, access: access, routes: allRoutes, operatorID: route.operatorID)) {
            startQuestion = RouteStart.begin(route, skipping: todaysRun(of: route).skippedOnRoute, in: activeRoute)
        }
    }

    /// What Create Route did, including any visits it left off.
    private var routeCreatedMessage: String {
        if createdRouteName.isEmpty {
            return skippedInactiveVisits > 0
                ? "The visits scheduled that day are all for inactive clients or properties."
                : "None of the visits scheduled that day has a client on file."
        }
        var text = "\"\(createdRouteName)\" has been added to your Routes tab."
        if skippedInactiveVisits == 1 {
            text += " 1 visit was left off because its client or property is inactive."
        } else if skippedInactiveVisits > 1 {
            text += " \(skippedInactiveVisits) visits were left off because their clients or properties are inactive."
        }
        return text
    }

    private func markComplete(_ visit: ScheduledVisit) {
        // Also continues the series if it needs a next visit, and records the
        // work in the Service Log (ServiceLog.complete), with Undo.
        undoCenter.complete(visit, among: liveVisits)
        Haptics.success()
    }

    /// Did this happen? → Done: Complete's path, but a route's job already
    /// on file for the visit's day becomes its record (ServiceLog.routeJob).
    private func markDone(_ visit: ScheduledVisit) {
        undoCenter.complete(visit, among: liveVisits, linkingRouteJob: true)
        Haptics.success()
    }

    /// The confirmation for Delete: a repeating visit with visits still to
    /// come offers this one or this and the rest, as the visit editor does.
    private func deleteButtons(for visit: ScheduledVisit) -> some View {
        Group {
            if VisitDeletion.offersSeries(visit, among: liveVisits) {
                Button("Delete This Visit Only", role: .destructive) { delete(visit, .thisVisit) }
                Button("Delete This & All Future Visits", role: .destructive) { delete(visit, .thisAndFuture) }
            } else {
                // The last of a series ends it, so it doesn't grow back.
                Button("Delete Visit", role: .destructive) {
                    delete(visit, VisitDeletion.singleDeleteScope(for: visit, among: liveVisits))
                }
            }
            Button("Cancel", role: .cancel) { }
        }
    }

    /// Held back for Undo's window, then deleted (UndoCenter.delete).
    private func delete(_ visit: ScheduledVisit, _ scope: VisitDeletion.Scope) {
        if visitToOpen?.id == visit.id { visitToOpen = nil }
        undoCenter.delete(visit, scope: scope, among: liveVisits)
    }
}

// MARK: - Calendar Dot View

private struct CalendarDotView: UIViewRepresentable {
    @Binding var selectedDate: Date
    let visitDateStrings: Set<String>
    var onLongPress: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedDate: $selectedDate, visitDateStrings: visitDateStrings, onLongPress: onLongPress)
    }

    func makeUIView(context: Context) -> UICalendarView {
        let cal = UICalendarView()
        cal.calendar = .current
        cal.locale = .current
        cal.fontDesign = .rounded
        cal.delegate = context.coordinator
        cal.clipsToBounds = true

        let sel = UICalendarSelectionSingleDate(delegate: context.coordinator)
        cal.selectionBehavior = sel

        let comps = Calendar.current.dateComponents([.year, .month, .day], from: selectedDate)
        sel.setSelected(comps, animated: false)

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.5
        cal.addGestureRecognizer(longPress)

        return cal
    }

    func updateUIView(_ uiView: UICalendarView, context: Context) {
        context.coordinator.onLongPress = onLongPress
        let old = context.coordinator.visitDateStrings
        let new = visitDateStrings
        if old != new {
            context.coordinator.visitDateStrings = new
            let toReload = old.union(new).compactMap { str -> DateComponents? in
                let parts = str.split(separator: "-").compactMap { Int($0) }
                guard parts.count == 3 else { return nil }
                return DateComponents(year: parts[0], month: parts[1], day: parts[2])
            }
            if !toReload.isEmpty {
                uiView.reloadDecorations(forDateComponents: toReload, animated: false)
            }
        }

        let comps = Calendar.current.dateComponents([.year, .month, .day], from: selectedDate)
        if let sel = uiView.selectionBehavior as? UICalendarSelectionSingleDate {
            let cur = sel.selectedDate
            if cur?.year != comps.year || cur?.month != comps.month || cur?.day != comps.day {
                sel.setSelected(comps, animated: false)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UICalendarView, context: Context) -> CGSize? {
        // No width proposed: the screen's, from the view's own window.
        let width = proposal.width ?? uiView.window?.windowScene?.screen.bounds.width ?? 390
        let height = uiView.sizeThatFits(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        ).height
        return CGSize(width: width, height: max(height, 320))
    }

    class Coordinator: NSObject, UICalendarViewDelegate, UICalendarSelectionSingleDateDelegate {
        var selectedDate: Binding<Date>
        var visitDateStrings: Set<String>
        var onLongPress: (() -> Void)?

        init(selectedDate: Binding<Date>, visitDateStrings: Set<String>, onLongPress: (() -> Void)? = nil) {
            self.selectedDate = selectedDate
            self.visitDateStrings = visitDateStrings
            self.onLongPress = onLongPress
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began else { return }
            onLongPress?()
        }

        func calendarView(_ calendarView: UICalendarView,
                          decorationFor dateComponents: DateComponents) -> UICalendarView.Decoration? {
            guard let y = dateComponents.year,
                  let m = dateComponents.month,
                  let d = dateComponents.day else { return nil }
            let key = String(format: "%04d-%02d-%02d", y, m, d)
            return visitDateStrings.contains(key) ? .default(color: .systemBlue, size: .small) : nil
        }

        func dateSelection(_ selection: UICalendarSelectionSingleDate,
                           didSelectDate dateComponents: DateComponents?) {
            guard let dc = dateComponents,
                  let date = Calendar.current.date(from: dc) else { return }
            selectedDate.wrappedValue = date
        }
    }
}

// MARK: - Weather Banner

private struct WeatherBannerRow: View {
    let status: WeatherStatus
    let freshness: String?
    let retry: () -> Void

    private var report: WeatherReport? {
        if case let .shown(report, _, _) = status { return report }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Current conditions
            HStack(spacing: 12) {
                if status == .loading {
                    ProgressView().controlSize(.small)
                    Text("Checking weather…")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                } else if let w = report?.current {
                    Image(systemName: w.symbolName)
                        .font(.title2)
                        .foregroundStyle(WeatherKind(w.description).iconColor)
                        .frame(width: 30)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("\(Int(w.temperatureF))°F")
                                .font(.headline.weight(.semibold))
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(w.description)
                                .font(.subheadline)
                                .foregroundStyle(PlowRColor.inkSecondary)
                        }
                        if w.windSpeedMph >= 1 {
                            Text("\(Int(w.windSpeedMph)) mph \(w.windDirectionLabel)")
                                .font(.caption)
                                .foregroundStyle(PlowRColor.inkSecondary)
                        }
                    }

                    Spacer()

                    Button(action: retry) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                            .foregroundStyle(PlowRColor.inkSecondary)
                            .frame(minWidth: PlowRLayout.minTapTarget, minHeight: PlowRLayout.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Refresh Weather")
                }
            }

            // 7-day forecast strip
            if let days = report?.days, !days.isEmpty {
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(days, id: \.date) { day in
                            forecastCell(day)
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
            // When it's from, or that it couldn't update (a tap tries again).
            WeatherFreshnessLine(status: status, text: freshness, retry: retry)
        }
        .padding(.vertical, 6)
    }

    private func forecastCell(_ day: DayForecast) -> some View {
        VStack(spacing: 3) {
            Text(day.date, format: .dateTime.weekday(.abbreviated))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PlowRColor.inkSecondary)
            Image(systemName: day.symbolName)
                .font(.subheadline)
                .foregroundStyle(WeatherKind(day.description).iconColor)
            if day.hasSignificantPrecip {
                Text(String(format: "%.1f\"", day.precipitationMm / 25.4))
                    .font(.caption2)
                    .foregroundStyle(PlowRColor.brand)
            } else {
                // As tall as the precipitation line, at any text size.
                Text(verbatim: "0.0\"").font(.caption2).hidden()
            }
            Text("\(Int(day.maxTempF))°")
                .font(.caption.weight(.semibold))
            Text("\(Int(day.minTempF))°")
                .font(.caption2)
                .foregroundStyle(PlowRColor.inkSecondary)
        }
        .frame(minWidth: 42)
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background {
            if Calendar.current.isDateInToday(day.date) {
                RoundedRectangle(cornerRadius: PlowRLayout.cornerSmall, style: .continuous)
                    .fill(PlowRColor.raised)
            }
        }
    }

}

/// Schedule's Past Due section: which visits are in it, the first few and
/// the rest on Show All, and which ask "Did this happen?".
enum PastDueList {
    /// How many show before Show All.
    static let limit = 3

    /// A visit this many calendar days or more before today asks "Did this
    /// happen?" (Done, Didn't Happen) instead of showing Complete. Counted
    /// in days from the visit's day, not hours: Monday's visit asks on
    /// Thursday, whatever its time.
    static let askAfterDays = 3

    /// Still scheduled and its time gone (ScheduledVisit.isPast, at `now`):
    /// a visit later today isn't past due.
    static func isPastDue(_ visit: ScheduledVisit, now: Date) -> Bool {
        visit.status == .scheduled && visit.scheduledDate < now
    }

    /// Whether a past-due visit asks "Did this happen?": `askAfterDays` or
    /// more days late. One a day or two late keeps the plain Complete.
    static func asksIfItHappened(_ visit: ScheduledVisit, now: Date, calendar: Calendar = .current) -> Bool {
        guard isPastDue(visit, now: now) else { return false }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: visit.scheduledDate),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        return days >= askAfterDays
    }

    static func shown<T>(_ overdue: [T], showingAll: Bool) -> [T] {
        showingAll ? overdue : Array(overdue.prefix(limit))
    }

    /// How many Show All would add: 0 hides it.
    static func hiddenCount<T>(_ overdue: [T], showingAll: Bool) -> Int {
        overdue.count - shown(overdue, showingAll: showingAll).count
    }
}

/// A visit's After Hours chip: the Schedule's row and the visit sheet show
/// the same one.
struct AfterHoursChip: View {
    var body: some View {
        StatusChip("After Hours", systemImage: "moon.fill", status: .neutral)
    }
}

/// A visit's Invoiced chip, the same on the Schedule's row and the visit
/// sheet. The row shows it by `ServiceLog.invoicedVisitIDs`, the sheet by
/// `VisitActions.facts`: `VisitActionsTests` holds the two to one answer.
struct InvoicedChip: View {
    var body: some View {
        StatusChip("Invoiced", systemImage: PlowRSymbol.document.name, status: .done)
    }
}
