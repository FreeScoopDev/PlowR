import SwiftUI
import SwiftData
import CoreLocation
import UIKit
import UserNotifications

struct DashboardView: View {
    @Environment(ActiveRouteStore.self) private var activeRoute
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Environment(\.access) private var access
    @Environment(\.dynamicTypeSize) private var typeSize

    // The signed-in business's rows only (HomeQueries): `all…` is all of
    // theirs. MainTabView makes this view again with the new ID when the
    // signed-in user changes, so the predicates follow.
    @Query private var allProfiles: [BusinessProfile]
    @Query private var allClients: [Client]
    @Query private var allVisits: [ScheduledVisit]
    /// A visit a delete is holding back for its Undo isn't shown (UndoCenter).
    @Environment(UndoCenter.self) private var undoCenter
    @Query private var allRoutes: [PlowRoute]
    @Query private var allProposals: [Proposal]
    @Query private var allRecords: [ServiceRecord]
    @Query private var allContracts: [Contract]
    @Query private var allServices: [ServiceItem]
    @Query private var allChecks: [TriggerCheck]
    /// Today's "+ N more": the Schedule tab, on today (MainTabView).
    var openTodayInSchedule: () -> Void = {}

    init(operatorID: String, openTodayInSchedule: @escaping () -> Void = {}) {
        self.openTodayInSchedule = openTodayInSchedule
        _allProfiles = Query(filter: HomeQueries.profiles(operatorID))
        _allClients = Query(filter: HomeQueries.clients(operatorID))
        _allVisits = Query(filter: HomeQueries.visits(operatorID), sort: \ScheduledVisit.scheduledDate)
        _allRoutes = Query(filter: HomeQueries.routes(operatorID), sort: \PlowRoute.createdAt, order: .reverse)
        _allProposals = Query(filter: HomeQueries.documents(operatorID))
        _allRecords = Query(filter: HomeQueries.records(operatorID))
        _allContracts = Query(filter: HomeQueries.contracts(operatorID))
        _allServices = Query(filter: HomeQueries.services(operatorID))
        _allChecks = Query(filter: HomeQueries.checks(operatorID))
    }

    /// An invoice paid more than its total, its payments open (needsALookRows).
    @State private var overpaidInvoice: Proposal?
    /// The service area's weather (WeatherStore, kept up by WeatherRefresh).
    private var weatherStore: WeatherStore { .shared }
    /// This business's area: one kept for another business is none.
    private var serviceArea: WeatherPlace? { weatherStore.serviceArea(for: authManager.userID) }
    private var areaWeather: WeatherReport? { weatherStore.report(for: serviceArea) }
    private var dashWeather: WeatherCondition? { areaWeather?.current }
    /// The coming days' forecast, for the storm card.
    private var forecastDays: [DayForecast] { areaWeather?.days ?? [] }
    /// Stand-in stops for the storm card's text (the message screen works
    /// from stops). Never saved.
    @State private var stormTextStops: [RouteStop]?
    private let iCloud = ICloudStatus.shared

    /// Today, refreshed when the app comes back and when the day changes:
    /// left open overnight, the page said yesterday's date.
    @State private var now = Date()
    @Environment(\.scenePhase) private var scenePhase

    /// Notifications not yet asked about (Get Started offers them).
    @State private var alertsUndecided = false
    /// The Get Started card was hidden (FirstRun.checklistHiddenKey).
    @State private var checklistHidden = false

    @State private var showingSettings = false
    @State private var gate: ProGate?
    @State private var showingAddClient = false
    @State private var showingContactScanner = false
    @State private var showingCreateRoute = false
    @State private var showingAddVisit = false
    /// A tapped Today visit: its sheet (VisitSheet).
    @State private var visitToOpen: ScheduledVisit?
    /// Log Work or New Invoice was tapped: the client is picked first.
    @State private var pickingClientFor: ClientShortcut?
    /// The client picked, and what for: Log Work or the invoice builder.
    @State private var clientShortcut: ClientShortcut.Target?
    /// All work not billed yet (Needs You), nil until worked out (.unbilledWorkSummary).
    @State private var unbilledWork: WorkBilling.Summary?

    // MARK: - Derived Data

    private var profile: BusinessProfile? {
        BusinessProfiles.current(allProfiles, operatorID: authManager.userID)
    }

    private var myClients: [Client] {
        allClients.filter { $0.operatorID == authManager.userID }
    }

    private var myProposals: [Proposal] {
        allProposals.filter { $0.operatorID == authManager.userID }
    }

    private var todayVisits: [ScheduledVisit] {
        allVisits.filter {
            $0.operatorID == authManager.userID &&
            $0.status == .scheduled &&
            !undoCenter.isPendingDeletion($0) &&
            Calendar.current.isDate($0.scheduledDate, inSameDayAs: now)
        }
    }

    private var upcomingVisits: [ScheduledVisit] {
        let tomorrow = Calendar.current.startOfDay(for: now).addingTimeInterval(86400)
        let weekEnd  = tomorrow.addingTimeInterval(86400 * 7)
        return allVisits.filter {
            $0.operatorID == authManager.userID &&
            $0.status == .scheduled &&
            !undoCenter.isPendingDeletion($0) &&
            $0.scheduledDate >= tomorrow &&
            $0.scheduledDate < weekEnd
        }.prefix(5).map { $0 }
    }

    private var outstandingBalance: Double {
        Payments.owed(myProposals)
    }

    /// A storm coming, if the business offers a snow service or has a
    /// contract trigger (StormWatch).
    private var storm: StormWatch.Storm? {
        StormWatch.storm(in: forecastDays, owner: authManager.userID, clients: allClients,
                         contracts: allContracts, services: allServices, checks: allChecks)
    }

    private var myRoutes: [PlowRoute] {
        allRoutes.filter { $0.operatorID == authManager.userID }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// For the overdue reminder: sample clients' invoices never count (SampleData).
    private var overdueCount: Int { NotificationService.overdueReminderCount(myProposals, clients: myClients) }

    // MARK: - Today, first (Joe, 2026-10-11)

    /// Can the plan start `route` (Access: free runs only the oldest).
    private func canStart(_ route: PlowRoute) -> Bool {
        access.canStartRoute(route, among: allRoutes, operatorID: authManager.userID)
    }

    /// What's waiting on the business, in order (DashboardToday.attention),
    /// with the first record of each kind to check, worked out once.
    private struct Waiting {
        var items: [DashboardAttention]
        var firstBilledTwice: Proposal?
        var firstRevisedTwice: Proposal?
        var firstOverpaid: Proposal?
    }

    private var waiting: Waiting {
        let overdue = myProposals.filter { $0.invoiceStatus == .overdue }
        let due = ContractInstallments.allDue(allContracts, operatorID: authManager.userID)
        let drafts = myProposals.filter { $0.isInvoice && $0.invoiceStatus == .draft }
        let billedTwice = ContractInstallments.duplicates(myProposals, operatorID: authManager.userID)
        let revisedTwice = InvoiceRevisions.revisedTwice(myProposals, operatorID: authManager.userID)
        let overpaid = Payments.overpaid(myProposals)
        let items = DashboardToday.attention(
            overdue: (overdue.count, Payments.balance(of: overdue)),
            paymentsDue: (due.count, ContractInstallments.amountDue(due, defaultTaxRate: profile?.defaultTaxRate)),
            unbilled: unbilledWork,
            readyToSend: (drafts.count, Payments.balance(of: drafts)),
            followUps: pipeline.filter(\.needsFollowUp).count,
            billedTwice: billedTwice.count,
            revisedTwice: revisedTwice.count,
            overpaid: overpaid.count)
        return Waiting(items: items, firstBilledTwice: billedTwice.first, firstRevisedTwice: revisedTwice.first,
                       firstOverpaid: overpaid.first)
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PlowRLayout.space4) {
                    header
                    getStarted
                    SampleDataCard()
                    iCloudBanner
                    ProStatusBanner()
                    if let storm {
                        // The forecast for everyone; its tools are PlowR Pro.
                        StormCard(storm: storm, routes: myRoutes, clients: myClients, text: { clients in
                            $gate.unless(ProGate.proFeature("Texting clients from the storm card", access)) {
                                stormTextStops = clients.enumerated().map { RouteStop(order: $0.offset, client: $0.element) }
                            }
                        }, mark: { trigger, below in
                            // Marking is Pro; taking a mark off never is (as on the contract page).
                            $gate.unless(below ? ProGate.proFeature("Marking below trigger", access) : nil) {
                                markBelowTrigger(trigger, on: storm.day, below: below)
                            }
                        })
                        if dashWeather == nil {
                            WeatherAttribution().frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                    todayCard
                    needsYouSection
                    moneySection
                    pipelineRow
                    if !upcomingVisits.isEmpty { upcomingCard }
                    quickActionsGrid
                }
                .padding(.horizontal, PlowRLayout.space4)
                .padding(.top, PlowRLayout.space1)
                .padding(.bottom, PlowRLayout.space6 + PlowRLayout.space2)
            }
            // Cards fade under the gear and the clock as they scroll, as
            // under a navigation bar: with no title, nothing else does.
            .scrollEdgeEffectStyle(.hard, for: .top)
            .background(PlowRColor.ground)
            .navigationTitle("Home")
            .navigationBarTitleDisplayMode(.inline)
            // The page's own heading (the date and the business) says where
            // you are: Barlow can't go in iOS 26's title (CLAUDE.md).
            .toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingSettings = true } label: {
                        Image(systemName: PlowRSymbol.settings.name)
                    }
                    .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // One search across clients, documents, routes and jobs.
                    NavigationLink { GlobalSearchView() } label: {
                        Image(systemName: PlowRSymbol.search.name)
                    }
                    .accessibilityLabel("Search")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HelpToolbarButton(screen: .home)
                }
            }
        }
        .onChange(of: access.plan, initial: true) { _, plan in ProStatusBanner.reopenOnSubscribe(plan) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { now = .now } }
        .unbilledWorkSummary($unbilledWork)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            now = .now
        }
        // Settings' Show Get Started clears the flag while Home sits under it.
        .sheet(isPresented: $showingSettings, onDismiss: readChecklistHidden) { NavigationStack { SettingsView() } }
        .sheet(isPresented: $showingAddClient)  { AddClientView() }
        .proGateSheet($gate)
        .sheet(isPresented: $showingContactScanner) { ContactScannerView() }
        .sheet(isPresented: $showingCreateRoute) { CreateRouteView() }
        .sheet(isPresented: $showingAddVisit)   { AddVisitView() }
        .sheet(item: $visitToOpen) { VisitSheet(visit: $0) }
        // Select Client as Documents' New Invoice opens it: picking one, or
        // adding one there, goes straight on.
        .sheet(item: $pickingClientFor) { shortcut in
            ClientPickerForProposalView(newClientKind: .existingCustomer, emptyMessage: shortcut.emptyMessage) {
                clientShortcut = ClientShortcut.Target(shortcut: shortcut, client: $0)
            }
        }
        // Each editor shows why instead when the plan is read only
        // (.editsNeedPro()), wherever it's opened from.
        .sheet(item: $clientShortcut) { target in
            switch target.shortcut {
            case .logWork: LogWorkView(client: target.client)
            case .newInvoice: ProposalBuilderView(client: target.client, isInvoiceMode: true)
            }
        }
        .sheet(isPresented: Binding(get: { stormTextStops != nil }, set: { if !$0 { stormTextStops = nil } })) {
            MassMessageView(stops: stormTextStops ?? [], allClients: myClients,
                            presets: StormCard.presets, kind: .text)
        }
        // Payments open as a sheet, as from an invoice's page.
        .sheet(item: $overpaidInvoice) { InvoicePaymentsView(invoice: $0) }
        // No tips while Get Started has steps left: it's the one thing to do.
        .onChange(of: showsGetStarted, initial: true) { _, shows in PlowRTips.update { PlowRTips.gettingStarted = shows } }
        // Settings' Show Get Started clears the flag while this page waits
        // in its tab.
        .onAppear(perform: readChecklistHidden)
        .task {
            iCloud.watch()
            // Notifications are asked for in setup and from Get Started,
            // with why: the alert used to appear the moment Home did.
            alertsUndecided = await UNUserNotificationCenter.current().notificationSettings()
                .authorizationStatus == .notDetermined
            NotificationService.shared.scheduleOverdueReminder(count: overdueCount)
            // The store refreshes the service area when the app comes to the
            // front; Home asks only when there's none yet (just signed in).
            if serviceArea == nil { await WeatherRefresh.shared.refreshServiceArea() }
        }
    }

    // MARK: - Header

    /// The day, the business (its profile, a tap away) and the weather.
    /// It replaces the profile card and the weather strip.
    private var header: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
            Text(now, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(PlowRFont.label)
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(PlowRColor.inkSecondary)
            NavigationLink { BusinessProfileView() } label: {
                HStack(spacing: PlowRLayout.space2) {
                    Text(profile?.companyName.dashNilIfEmpty ?? "My Business")
                        .font(PlowRFont.screenTitle)
                        .foregroundStyle(PlowRColor.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.inkSecondary)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens your business profile")
            .accessibilityAddTraits(.isHeader)
            if let w = dashWeather {
                Button { WeatherLink.open() } label: {
                    HStack(spacing: PlowRLayout.space2) {
                        Image(systemName: w.symbolName)
                            .foregroundStyle(WeatherKind(w.description).iconColor)
                        Text("\(Int(w.temperatureF))°F").font(PlowRFont.number)
                        Text(w.description)
                        Text("· \(Int(w.windSpeedMph)) mph \(w.windDirectionLabel)")
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                    .font(.subheadline)
                    .foregroundStyle(PlowRColor.ink)
                    .frame(minHeight: PlowRLayout.minTapTarget)
                }
                .buttonStyle(.plain)
            }
            // When it's from, or that it couldn't update (a tap tries again).
            WeatherFreshnessLine(status: weatherStore.status(for: serviceArea),
                                 text: weatherStore.freshnessText(for: serviceArea)) {
                Task { await WeatherRefresh.shared.refreshServiceArea(force: true) }
            }
            // WeatherKit's attribution, under the conditions it supplied (the
            // storm card's forecast alone gets it under the card).
            if dashWeather != nil {
                WeatherAttribution()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Get Started

    private var checklist: FirstRun.Checklist {
        FirstRun.checklist(profile: profile, clients: myClients, routes: myRoutes,
                           documents: myProposals, alertsUndecided: alertsUndecided)
    }

    /// The one read of the hidden flag (FirstRun.isChecklistHidden): the
    /// body uses it, and `readChecklistHidden` copies it into the state on
    /// appearing and when Settings closes, so the card comes back after
    /// Show Get Started.
    private var isChecklistHidden: Bool { FirstRun.isChecklistHidden(operatorID: authManager.userID) }

    private func readChecklistHidden() { checklistHidden = isChecklistHidden }

    /// Read here, not after the page appears: a hidden card flashed up.
    private var showsGetStarted: Bool {
        let id = authManager.userID
        return FirstRun.showsChecklist(completedSetup: UserDefaults.standard.bool(forKey: FirstRun.completedKey(id)),
                                       hidden: checklistHidden || isChecklistHidden,
                                       checklist: checklist)
    }

    @ViewBuilder
    private var getStarted: some View {
        if showsGetStarted {
            GetStartedCard(checklist: checklist,
                           addClient: { $gate.unless(ProGate.addClient(access)) { showingAddClient = true } },
                           newRoute: {
                               $gate.unless(ProGate.createRoute(access, routes: allRoutes, operatorID: authManager.userID)) {
                                   showingCreateRoute = true
                               }
                           },
                           newInvoice: { pickingClientFor = .newInvoice },
                           offersSampleData: SampleData.isOffered(clientCount: myClients.count, routeCount: myRoutes.count, iCloud: iCloud.state, watch: .shared),
                           exploreSampleData: {
                               SampleData.add(operatorID: authManager.userID, in: modelContext)
                           },
                           hide: {
                               FirstRun.hideChecklist(operatorID: authManager.userID)
                               withAnimation { checklistHidden = true }
                           },
                           alertsUndecided: $alertsUndecided,
                           alertsAllowed: {
                               NotificationService.shared.scheduleOverdueReminder(count: overdueCount)
                               NotificationService.shared.scheduleWeatherAlert(for: forecastDays, storm: storm)
                           })
        }
    }

    // MARK: - iCloud

    /// Said once, in place, and closable. It used to be an alert that came
    /// back every time the Dashboard appeared, and only when the iCloud
    /// database failed to open, never for a user not signed in to iCloud.
    @ViewBuilder
    private var iCloudBanner: some View {
        switch iCloud.homeCard {
        case .blocked(let blocked): uploadsBlockedCard(blocked)
        case .account(let banner): accountCard(banner)
        case nil: EmptyView()
        }
    }

    /// Uploads to iCloud are blocked (iCloud full, or failing for long):
    /// red, with no close button, until an upload works again (SyncHealth).
    private func uploadsBlockedCard(_ blocked: ICloudStatus.Warning) -> some View {
        let shape = RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous)
        return VStack(alignment: .leading, spacing: PlowRLayout.space3) {
            IconCardRow {
                IconBadge(systemImage: "exclamationmark.icloud", status: .overdue, size: 36)
            } content: {
                VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                    Text(blocked.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.Status.overdue.text)
                    Text(blocked.message)
                        .font(.caption)
                        .foregroundStyle(PlowRColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                EmptyView()
            }
            Button("Open Settings") {
                // No app can open iCloud's own page: this is the Settings
                // app, and the card says where to go from there.
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.plowRSecondary)
        }
        .padding(PlowRLayout.space3)
        .background(PlowRColor.Status.overdue.soft, in: shape)
        .overlay(shape.strokeBorder(PlowRColor.Status.overdue.fill))
        .accessibilityElement(children: .contain)
    }

    private func accountCard(_ banner: ICloudStatus.Warning) -> some View {
        Group {
            PlowRCard {
                IconCardRow {
                    IconBadge(systemImage: "icloud.slash", status: .owed, size: 36)
                } content: {
                    VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                        Text(banner.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PlowRColor.ink)
                        Text(banner.message)
                            .font(.caption)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                } trailing: {
                    Button {
                        iCloud.dismissBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(PlowRColor.inkSecondary)
                            .frame(minWidth: PlowRLayout.minTapTarget, minHeight: PlowRLayout.minTapTarget)  // In gloves, too.
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Hide")
                }
                .padding(PlowRLayout.space3)
            }
        }
    }

    /// The storm card's mark: the client's contracted places, that day.
    private func markBelowTrigger(_ trigger: StormWatch.Trigger, on day: Date, below: Bool) {
        if below {
            TriggerChecks.mark(clientID: trigger.clientID, clientName: trigger.clientName,
                               places: TriggerChecks.contractPlaces(of: trigger.clientID, on: day, contracts: allContracts,
                                                                    services: allServices),
                               on: day, operatorID: authManager.userID, in: modelContext)
        } else {
            TriggerChecks.unmark(trigger.clientID, on: day, in: modelContext)
        }
    }

    // MARK: - Today

    /// Today's route, ready to start, and today's visits. The route's page
    /// is where a run starts (skip a stop today, below trigger, the
    /// load-out), so the copper button opens it rather than starting blind.
    private var todayCard: some View {
        let runs = lastRuns
        let leadRoute = DashboardToday.leadRoute(myRoutes, lastRuns: runs, canStart: canStart)
        return VStack(alignment: .leading, spacing: PlowRLayout.space2) {
            sectionLabel("Today", badge: todayVisits.isEmpty ? nil : "\(todayVisits.count) visit\(todayVisits.count == 1 ? "" : "s")")
            PlowRCard {
                if let route = leadRoute {
                    leadRouteRow(route, lastRuns: runs)
                } else if todayVisits.isEmpty {
                    nothingToday
                }
                if !todayVisits.isEmpty {
                    if leadRoute != nil { Divider().overlay(PlowRColor.line) }
                    ForEach(Array(todayVisits.prefix(5).enumerated()), id: \.element.id) { i, visit in
                        if i > 0 { Divider().overlay(PlowRColor.line).padding(.leading, rowTextInset) }
                        visitRow(visit)
                    }
                    if todayVisits.count > 5 {
                        Divider().overlay(PlowRColor.line)
                        // The rest are on the Schedule, which opens on today.
                        Button(action: openTodayInSchedule) {
                            Text("+ \(todayVisits.count - 5) more")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(PlowRColor.brand)
                                .frame(maxWidth: .infinity, minHeight: PlowRLayout.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(todayVisits.count - 5 == 1 ? "1 more visit today" : "\(todayVisits.count - 5) more visits today")
                        .accessibilityHint("Opens the Schedule")
                    }
                }
            }
        }
    }

    private var lastRuns: [String: Date] { RouteFacts.lastRuns(in: allRecords) }

    private func leadRouteRow(_ route: PlowRoute, lastRuns: [String: Date]) -> some View {
        let run = RouteRunSummary(route: route, store: activeRoute)
        let minutes = RouteFacts.estimatedMinutes(of: RouteRunSummary.stops(of: route, store: activeRoute),
                                                  clients: myClients)
        let others = myRoutes.count - 1
        let state = DashboardToday.leadState(done: run.done, total: run.total, isDone: run.isDone,
                                             lastRun: lastRuns[route.id.uuidString], canStart: canStart(route),
                                             now: now)
        return VStack(alignment: .leading, spacing: PlowRLayout.space3) {
            // Large text: the route's name takes the full width, its stop
            // count and time under it (`AdaptiveRow`).
            AdaptiveRow(alignment: .firstTextBaseline, spacing: nil, spacerMinLength: PlowRLayout.space2) {
                Text(route.name)
                    .font(PlowRFont.title)
                    .foregroundStyle(PlowRColor.ink)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            } trailing: {
                Text(run.total == 0 ? "No stops"
                     : "\(run.total) stop\(run.total == 1 ? "" : "s")" + (minutes > 0 ? " · \(RouteFacts.duration(minutes))" : ""))
                    .font(.subheadline)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            switch state {
            case .doneToday:
                StatusChip("Done today · \(run.total) of \(run.total)", systemImage: PlowRSymbol.complete.name, status: .done)
            case let .partlyDone(done, total):
                StatusChip("\(done) of \(total) done today", status: .owed)
            case .ready, .locked:
                EmptyView()
            }
            // The route's page is where a run starts (and where the plan says
            // why one can't): a route ready to go gets the copper button.
            if state == .ready && run.total > 0 {
                NavigationLink { RouteDetailView(route: route) } label: {
                    Label("Start Route", systemImage: PlowRSymbol.route.name)
                }
                .buttonStyle(.plowRAction)
            } else {
                NavigationLink { RouteDetailView(route: route) } label: {
                    Label(run.total == 0 ? "Add Stops" : "Open Route", systemImage: PlowRSymbol.route.name)
                }
                .buttonStyle(.plowRSecondary)
            }
            if others > 0 {
                NavigationLink { RouteListView() } label: {
                    Text(others == 1 ? "1 other route" : "\(others) other routes")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.brand)
                        .frame(minHeight: PlowRLayout.minTapTarget)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(PlowRLayout.space4)
    }

    /// No route and nothing booked: the two ways to put something on.
    private var nothingToday: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space3) {
            Text("Nothing on today")
                .font(.body.weight(.semibold))
                .foregroundStyle(PlowRColor.ink)
            switch FirstRunOffers.nothingToday(clients: myClients) {
            case .addClient:
                Button { $gate.unless(ProGate.addClient(access)) { showingAddClient = true } } label: {
                    Label("New Client", systemImage: PlowRSymbol.addClient.name)
                }
                .buttonStyle(.plowRSecondary)
            case .routeOrVisit:
                HStack(spacing: PlowRLayout.space2) {
                    Button {
                        $gate.unless(ProGate.createRoute(access, routes: allRoutes, operatorID: authManager.userID)) {
                            showingCreateRoute = true
                        }
                    } label: {
                        Label("New Route", systemImage: PlowRSymbol.route.name)
                    }
                    .buttonStyle(.plowRSecondary)
                    Button { showingAddVisit = true } label: {
                        Label("Schedule Visit", systemImage: "calendar.badge.plus")
                    }
                    .buttonStyle(.plowRSecondary)
                }
            }
        }
        .padding(PlowRLayout.space4)
    }

    /// Opens the visit's sheet: Record Services, Complete, Complete &
    /// Invoice, and Open Client for the client's page.
    private func visitRow(_ visit: ScheduledVisit) -> some View {
        Button { visitToOpen = visit } label: {
            visitRowContent(visit)
        }
        .buttonStyle(.plain)
    }

    /// Where a row's text starts (row padding, icon column, gap), so a
    /// separator lines up with it, as iOS lists do.
    /// At accessibility sizes the icon is above the text (`IconRow`) and a
    /// Coming Up row's date is inline, so a separator starts at the row's edge.
    private var rowTextInset: CGFloat {
        typeSize.isAccessibilitySize ? PlowRLayout.space4 : PlowRLayout.space4 + 36 + PlowRLayout.space3
    }

    private func visitRowContent(_ visit: ScheduledVisit) -> some View {
        // Large text: the time, then the minutes, under the name; the chevron
        // stays at the trailing edge.
        let large = typeSize.isAccessibilitySize
        let minutes = Text("\(visit.estimatedMinutes)m").font(.caption).foregroundStyle(PlowRColor.inkSecondary)
        return HStack(spacing: PlowRLayout.space3) {
            IconRow {
                IconBadge(systemImage: PlowRSymbol.schedule.name, status: visit.status.chipStatus, size: 36)
            } content: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(visit.clientName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.ink)
                        .lineLimit(large ? nil : 1)
                    Text(visit.scheduledDate, style: .time)
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                    if large && visit.estimatedMinutes > 0 { minutes }
                }
            }
            Spacer()
            if !large && visit.estimatedMinutes > 0 { minutes }
            chevron
        }
        .padding(.horizontal, PlowRLayout.space4)
        .padding(.vertical, PlowRLayout.space3)
        .contentShape(Rectangle())
    }

    // MARK: - Needs you

    /// What's waiting on the business, each opening where it's dealt with.
    /// With nothing waiting it says so, so an empty section isn't mistaken
    /// for one that didn't load.
    private var needsYouSection: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space2) {
            sectionLabel("Needs You")
            PlowRCard {
                let waiting = waiting
                let items = waiting.items
                if items.isEmpty {
                    HStack(spacing: PlowRLayout.space3) {
                        IconRow {
                            IconBadge(systemImage: PlowRSymbol.complete.name, status: .done, size: 36)
                        } content: {
                            Text("All caught up")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(PlowRColor.ink)
                        }
                        Spacer()
                    }
                    .padding(PlowRLayout.space4)
                } else {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        if i > 0 { Divider().overlay(PlowRColor.line).padding(.leading, rowTextInset) }
                        attentionRow(item, waiting: waiting)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func attentionRow(_ item: DashboardAttention, waiting: Waiting) -> some View {
        switch item.kind {
        case .overdue:
            NavigationLink { ProposalListView(initialFilter: .overdue) } label: {
                attentionContent(item, symbol: "exclamationmark.circle.fill", status: .overdue)
            }
            .buttonStyle(.plain)
        case .paymentsDue:
            HStack(spacing: PlowRLayout.space3) {
                attentionText(item, symbol: "calendar.badge.clock", status: .owed)
                Button {
                    $gate.unless(ProGate.edit(access)) {
                        ContractInstallments.makeAllDue(operatorID: authManager.userID, in: modelContext)
                    }
                } label: {
                    Text(item.count == 1 ? "Make Invoice" : "Make Invoices")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.brand)
                        .frame(minHeight: PlowRLayout.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, PlowRLayout.space4)
            .padding(.vertical, PlowRLayout.space2)
        case .unbilledWork:
            UnbilledWorkRow { attentionContent(item, symbol: PlowRSymbol.billWork.name, status: .owed, detail: item.detail) }
        case .readyToSend:
            NavigationLink { ProposalListView(initialFilter: .draft) } label: {
                attentionContent(item, symbol: PlowRSymbol.document.name, status: nil)
            }
            .buttonStyle(.plain)
        case .followUps:
            NavigationLink { PipelineView() } label: {
                attentionContent(item, symbol: "clock", status: .owed)
            }
            .buttonStyle(.plain)
        case .billedTwice:
            if let first = waiting.firstBilledTwice {
                NavigationLink { ProposalDetailView(proposal: first) } label: {
                    attentionContent(item, symbol: PlowRSymbol.warning.name, status: .owed,
                                     detail: "\(first.clientName) \(first.invoiceNumber): delete or void one of its invoices.")
                }
                .buttonStyle(.plain)
            }
        case .revisedTwice:
            if let first = waiting.firstRevisedTwice {
                NavigationLink { ProposalDetailView(proposal: first) } label: {
                    attentionContent(item, symbol: PlowRSymbol.warning.name, status: .owed,
                                     detail: InvoiceRevisions.dashboardDetail(for: first, among: myProposals))
                }
                .buttonStyle(.plain)
            }
        case .overpaid:
            if let first = waiting.firstOverpaid {
                Button { overpaidInvoice = first } label: {
                    attentionContent(item, symbol: PlowRSymbol.warning.name, status: .owed,
                                     detail: "\(first.clientName) \(first.invoiceNumber): a payment may be recorded twice, or the client is owed a credit.")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func attentionContent(_ item: DashboardAttention, symbol: String, status: PlowRColor.Status?,
                                  detail: String? = nil) -> some View {
        HStack(spacing: PlowRLayout.space3) {
            attentionText(item, symbol: symbol, status: status, detail: detail)
            chevron
        }
        .padding(.horizontal, PlowRLayout.space4)
        .padding(.vertical, PlowRLayout.space3)
        .contentShape(Rectangle())
    }

    private func attentionText(_ item: DashboardAttention, symbol: String, status: PlowRColor.Status?,
                               detail: String? = nil) -> some View {
        HStack(spacing: PlowRLayout.space3) {
            IconRow {
                IconBadge(systemImage: symbol, status: status, size: 36)
            } content: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.ink)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                    } else if let amount = item.amount, amount > 0 {
                        Text(Money.text(amount))
                            .font(.caption)
                            .foregroundStyle(status?.text ?? PlowRColor.inkSecondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Money

    /// What's owed, and what came in this month.
    private var moneySection: some View {
        let month = Calendar.current.dateInterval(of: .month, for: now)
            ?? DateInterval(start: now, duration: 0)
        let received = Payments.received(myProposals, in: month)
        return VStack(alignment: .leading, spacing: PlowRLayout.space2) {
            sectionLabel("Money")
            StatTileRow {
                // Outstanding opens what's owed by how late it is.
                NavigationLink { MoneyOwedView() } label: {
                    StatTile(value: Money.whole(outstandingBalance),
                             label: "Owed", status: outstandingBalance > 0 ? .owed : nil)
                }
                .buttonStyle(.plain)
                NavigationLink { ClientStatsView() } label: {
                    StatTile(value: Money.whole(received),
                             label: "In this month", status: received > 0 ? .done : nil)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Pipeline

    /// Clients who aren't customers yet (Pipeline).
    private var pipeline: [Pipeline.Entry] {
        Pipeline.entries(allClients, operatorID: authManager.userID,
                         facts: Pipeline.Facts(documents: allProposals, records: allRecords, visits: allVisits,
                                               stops: allRoutes.flatMap { $0.stops ?? [] },
                                               hiding: undoCenter.pendingDeletions))
    }

    /// Leads and quotes, when there are any: each opens the Pipeline.
    /// Follow-ups are in Needs You.
    @ViewBuilder
    private var pipelineRow: some View {
        let entries = pipeline.filter { $0.stage != .lost }
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                sectionLabel("Pipeline")
                let leads = entries.filter { $0.stage == .lead }.count
                let quoted = entries.filter { $0.stage == .quoted }.count
                StatTileRow {
                    NavigationLink { PipelineView() } label: {
                        StatTile(value: "\(leads)", label: "Leads", status: leads > 0 ? Pipeline.Stage.lead.chipStatus : nil)
                    }
                    .buttonStyle(.plain)
                    NavigationLink { PipelineView() } label: {
                        StatTile(value: "\(quoted)", label: "Quoted", status: quoted > 0 ? Pipeline.Stage.quoted.chipStatus : nil)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Upcoming

    private var upcomingCard: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space2) {
            sectionLabel("Coming Up")
            PlowRCard {
                ForEach(Array(upcomingVisits.enumerated()), id: \.element.id) { i, visit in
                    if i > 0 { Divider().overlay(PlowRColor.line).padding(.leading, rowTextInset) }
                    let client = allClients.first { $0.id.uuidString == visit.clientID }
                    let rowContent = upcomingVisitRow(visit)
                    if let client {
                        NavigationLink { ClientPageView(client: client) } label: { rowContent }
                            .buttonStyle(.plain)
                    } else {
                        rowContent
                    }
                }
            }
        }
    }

    private func upcomingVisitRow(_ visit: ScheduledVisit) -> some View {
        // Large text: the date is a line of text ("Mon, Nov 9") under the
        // name, not a 36 pt column beside it.
        let large = typeSize.isAccessibilitySize
        return HStack(spacing: PlowRLayout.space3) {
            if !large {
                VStack(spacing: 0) {
                    Text(visit.scheduledDate, format: .dateTime.weekday(.abbreviated))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PlowRColor.inkSecondary)
                        .textCase(.uppercase)
                    Text(visit.scheduledDate, format: .dateTime.day())
                        .font(PlowRFont.number)
                        .foregroundStyle(PlowRColor.ink)
                }
                .frame(width: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(visit.clientName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PlowRColor.ink)
                    .lineLimit(large ? nil : 1)
                if large {
                    Text(visit.scheduledDate, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                        .font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                }
                Text(visit.scheduledDate, style: .time)
                    .font(.caption).foregroundStyle(PlowRColor.inkSecondary)
            }
            Spacer()
            if visit.isAfterHours {
                Image(systemName: "moon.fill").font(.caption2).foregroundStyle(PlowRColor.inkSecondary)
                    .accessibilityLabel("After hours")
            }
            chevron
        }
        .padding(.horizontal, PlowRLayout.space4)
        .padding(.vertical, PlowRLayout.space3)
        .contentShape(Rectangle())
    }

    // MARK: - Quick Actions

    private var quickActionsGrid: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space2) {
            sectionLabel("Quick Actions")
            // Eight actions, two columns (one at accessibility sizes), the
            // everyday ones first and the look-backs last: Season Report,
            // Work Log, then Expenses. Settings is the gear at the top.
            LazyVGrid(columns: typeSize.isAccessibilitySize
                        ? [GridItem(.flexible())]
                        : [GridItem(.flexible(), spacing: PlowRLayout.tileSpacing),
                           GridItem(.flexible(), spacing: PlowRLayout.tileSpacing)],
                      spacing: PlowRLayout.tileSpacing) {
                Menu {
                    Button { $gate.unless(ProGate.addClient(access)) { showingAddClient = true } } label: {
                        Label("New Client", systemImage: PlowRSymbol.addClient.name)
                    }
                    if CameraPicker.isAvailable {
                        Button { $gate.unless(ProGate.addClient(access)) { showingContactScanner = true } } label: {
                            Label("Scan with Camera", systemImage: "camera.viewfinder")
                        }
                    }
                } label: {
                    quickActionLabel("New Client", icon: PlowRSymbol.addClient.name)
                }
                .buttonStyle(.plain)
                quickAction("Schedule Visit", icon: "calendar.badge.plus") { showingAddVisit = true }
                quickAction("Log Work", icon: PlowRSymbol.logWork.name) { pickingClientFor = .logWork }
                quickAction("New Invoice", icon: "doc.badge.arrow.up") { pickingClientFor = .newInvoice }
                quickAction("New Route", icon: PlowRSymbol.route.name) {
                    $gate.unless(ProGate.createRoute(access, routes: allRoutes, operatorID: authManager.userID)) { showingCreateRoute = true }
                }
                NavigationLink { ClientStatsView() } label: {
                    quickActionLabel("Season Report", icon: "chart.bar.doc.horizontal")
                }
                .buttonStyle(.plain)
                NavigationLink { WorkLogView() } label: {
                    quickActionLabel("Work Log", icon: PlowRSymbol.workLog.name)
                }
                .buttonStyle(.plain)
                // Fuel and materials are logged where they're bought: from Home.
                NavigationLink { ExpensesView() } label: {
                    quickActionLabel("Expenses", icon: PlowRSymbol.expense.name)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func quickActionLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: PlowRLayout.space3) {
            IconRow {
                IconBadge(systemImage: icon, size: 32)
            } content: {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PlowRColor.ink)
                    // Two lines at the most below accessibility sizes: on a
                    // 375-pt phone "Schedule Visit" and "Season Report" were
                    // cut off on one.
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.85)
            }
            Spacer(minLength: 0)
        }
        .padding(PlowRLayout.space3)
        // As tall as the row: a two-line name beside a one-line one.
        .frame(minHeight: PlowRLayout.secondaryTapTarget + PlowRLayout.space2, maxHeight: .infinity)
        .background(PlowRColor.surface,
                    in: RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous)
            .strokeBorder(PlowRColor.line))
        .contentShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
    }

    private func quickAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            quickActionLabel(title, icon: icon)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Shared Helpers

    /// A section's label: small capitals, as on the route screen, with an
    /// optional count beside it.
    private func sectionLabel(_ title: String, badge: String? = nil) -> some View {
        HStack(spacing: PlowRLayout.space2) {
            Text(title)
                .font(PlowRFont.label)
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(PlowRColor.inkSecondary)
                .accessibilityAddTraits(.isHeader)
            if let badge {
                StatusChip(badge, status: .scheduled)
            }
            Spacer()
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(PlowRColor.inkSecondary)
            .accessibilityHidden(true)
    }
}

// MARK: - Client Shortcuts

/// Home's Quick Actions that start from a client: pick one, then go on.
enum ClientShortcut: String, Identifiable {
    case logWork, newInvoice

    var id: String { rawValue }

    /// What Select Client says with no clients yet.
    var emptyMessage: String {
        switch self {
        case .logWork: "Add a client to log work for them."
        case .newInvoice: "Add a client to create an invoice."
        }
    }

    /// The client picked, for the sheet that follows.
    struct Target: Identifiable {
        let id = UUID()
        let shortcut: ClientShortcut
        let client: Client
    }
}

// MARK: - String Helpers (file-private)

private extension String {
    var dashNilIfEmpty: String? { isEmpty ? nil : self }
}
