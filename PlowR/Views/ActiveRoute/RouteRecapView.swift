import SwiftUI
import TipKit
import SwiftData
import CoreData
import Combine
import MapKit

struct RouteRecapView: View {
    let route: PlowRoute
    let stops: [RouteStop]
    let allClients: [Client]
    let onEndRoute: () -> Void
    /// The run being recapped (ActiveRouteStore.runID), so editing a stop's
    /// services updates that run's Service Log record.
    var runID: UUID?
    /// Siri and Control Center, then the widget: one at a time (RouteTips).
    @State private var tips = TipGroup(.ordered) {
        SiriTip()
        WidgetTip()
    }
    /// When the run started: the time on the route, and when a stop never
    /// completed is taken to have been worked.
    var runStartedAt: Date?
    /// The route's date (ActiveRouteStore.runDay): which day's visit a stop
    /// never completed is.
    var runDay: Date?
    /// The clients of the stops the run hasn't reached (the current one and
    /// those after it, `ActiveRouteStore.notDone`): End Route asks first.
    var notDone: [String] = []
    @State private var confirmingEnd = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editingStop: RouteStop?
    /// This run's Service Log records, live: a departure GPS catches while
    /// the recap is open shows.
    @Query private var runRecords: [ServiceRecord]
    @Environment(\.modelContext) private var modelContext
    /// The catalog, for Record Expected Services (RecapServiceRecorder).
    @Query private var allServices: [ServiceItem]
    /// Record Expected Services' confirmation, with the stops it names.
    @State private var confirmingExpected: ExpectedServicesPlan?
    /// What Confirm left to say, shown once its sheet has closed.
    @State private var expectedNote: String?
    @State private var shownExpectedNote: String?
    /// Record Expected Services' plan, kept until something it depends on changes.
    @State private var planMemo = RecapPlanMemo()
    /// Counts the database's saves and synced changes, for `planMemo`.
    @State private var dataVersion = 0
    /// All work not billed yet, for the offer above End Route.
    @State private var unbilledWork: WorkBilling.Summary?

    init(route: PlowRoute, stops: [RouteStop], allClients: [Client], onEndRoute: @escaping () -> Void,
         runID: UUID? = nil, runStartedAt: Date? = nil, runDay: Date? = nil, notDone: [String] = []) {
        self.route = route
        self.notDone = notDone
        self.stops = stops
        self.allClients = allClients
        self.onEndRoute = onEndRoute
        self.runID = runID
        self.runStartedAt = runStartedAt
        self.runDay = runDay
        // No run, no records: an ID nothing has.
        let id = runID?.uuidString ?? "none"
        _runRecords = Query(filter: #Predicate<ServiceRecord> { $0.runID == id })
    }

    private var completedStops: [RouteStop] {
        stops.filter { $0.actualMinutes > 0 || !$0.completedServiceIDs.isEmpty }
    }

    private var skippedStops: [RouteStop] {
        stops.filter { $0.actualMinutes == 0 && $0.completedServiceIDs.isEmpty }
    }

    private var geocodedStops: [RouteStop] {
        stops.filter { $0.latitude != 0 && $0.longitude != 0 }
    }

    private var mapCameraPosition: MapCameraPosition {
        guard !geocodedStops.isEmpty else { return .automatic }
        if geocodedStops.count == 1 {
            let s = geocodedStops[0]
            return .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: s.latitude, longitude: s.longitude),
                latitudinalMeters: 1200, longitudinalMeters: 1200
            ))
        }
        guard let bounds = CoordinateBounds(latitudes: geocodedStops.map(\.latitude),
                                            longitudes: geocodedStops.map(\.longitude)) else {
            return .automatic
        }
        return .region(bounds.region())
    }

    var body: some View {
        NavigationStack {
            List {
                summarySection

                if let tip = tips.currentTip {
                    Section {
                        TipView(tip)
                    }
                    .listRowBackground(PlowRColor.surface)
                }

                if !geocodedStops.isEmpty {
                    mapSection
                }

                if !completedStops.isEmpty {
                    let onSite = timesOnSite
                    Section(title: "Completed Stops") {
                        ForEach(Array(completedStops.enumerated()), id: \.element.id) { idx, stop in
                            stopRow(stop, index: idx + 1, completed: true, onSite: onSite)
                        }
                    }
                    .listRowBackground(PlowRColor.surface)
                }

                // Not gated: Record Services here isn't (a running route never is).
                let expectedPlan = RecapServiceRecorder.plan(stops: stops, catalog: allServices,
                                                             operatorID: route.operatorID, run: runID,
                                                             records: runRecords, in: modelContext,
                                                             memo: planMemo, dataVersion: dataVersion)
                if !expectedPlan.isEmpty {
                    Section {
                        Button {
                            confirmingExpected = ExpectedServicesPlan(stops: expectedPlan)
                        } label: {
                            Label(RecapServices.buttonTitle(count: expectedPlan.count),
                                  systemImage: PlowRSymbol.services.name)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plowRSecondary)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    }
                    .listRowBackground(PlowRColor.surface)
                }

                if !skippedStops.isEmpty {
                    Section(title: "Not Serviced") {
                        ForEach(Array(skippedStops.enumerated()), id: \.element.id) { idx, stop in
                            stopRow(stop, index: completedStops.count + idx + 1, completed: false)
                        }
                    }
                    .listRowBackground(PlowRColor.surface)
                }

                UnbilledWorkRecapSection(summary: unbilledWork)

                Section {
                    Button {
                        // Stops not reached yet: said, and asked, before ending.
                        if notDone.isEmpty { endRoute() } else { confirmingEnd = true }
                    } label: {
                        Label("End Route", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plowRAction)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                }
                .listRowBackground(PlowRColor.surface)
            }
            .plowRGrouped()
            // Follows saves, so the figure moves when Record Expected
            // Services records its jobs; a hidden recap never fetches.
            .unbilledWorkSummary($unbilledWork)
            // The widget's tip is for someone without the widget.
            .task { await PlowRTips.checkRouteWidget() }
            // Delivered later on the main queue, as the route screen's: a
            // poster off the main thread never waits for this screen (#194).
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)
                .merge(with: NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange))
                .receive(on: DispatchQueue.main)) { _ in dataVersion &+= 1 }
            .navigationTitle("Route Recap")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { dismiss() }
                }
            }
        }
        .sheet(item: $editingStop) { stop in
            StopServiceRecorderView(
                stop: stop,
                client: allClients.first { $0.id == stop.clientID },
                operatorID: route.operatorID,
                runID: runID,
                stopStartedAt: runStartedAt,
                runDay: runDay
            )
        }
        .sheet(item: $confirmingExpected, onDismiss: showExpectedNote) { plan in
            RecordExpectedServicesSheet(planned: plan.stops) {
                let outcome = RecapServiceRecorder.record(plan.stops, stops: stops, catalog: allServices,
                                                          operatorID: route.operatorID, run: runID, in: modelContext)
                expectedNote = RecapServices.afterConfirm(saveFailed: outcome.saveFailed,
                                                          notRecorded: outcome.notRecorded)
            }
        }
        .alert(EndRouteCheck.title(notDone: notDone.count), isPresented: $confirmingEnd) {
            Button("End Route", role: .destructive) { endRoute() }
            Button("Keep Going", role: .cancel) {}
        } message: {
            Text(EndRouteCheck.message(names: notDone))
        }
        .alert("Not Recorded", isPresented: Binding(get: { shownExpectedNote != nil },
                                                    set: { if !$0 { shownExpectedNote = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shownExpectedNote ?? "")
        }
    }

    private func endRoute() {
        dismiss()
        onEndRoute()
    }

    /// Once the confirmation has closed: an alert can't show over a closing sheet.
    private func showExpectedNote() {
        shownExpectedNote = expectedNote
        expectedNote = nil
    }

    /// Record Expected Services' confirmation, as a sheet item.
    private struct ExpectedServicesPlan: Identifiable {
        let id = UUID()
        let stops: [RecapServices.Planned]
    }

    // MARK: - Summary

    private var summarySection: some View {
        Section {
            StatTileRow {
                StatTile(value: "\(completedStops.count)", label: "Serviced", status: .done)
                if skippedStops.count > 0 {
                    StatTile(value: "\(skippedStops.count)", label: "Skipped", status: .owed)
                }
                let totalMin = StopMinutes.onRoute(runStartedAt: runStartedAt,
                                                   completions: runRecords.map(\.performedAt),
                                                   stopMinutes: stops.reduce(0) { $0 + $1.actualMinutes })
                if totalMin > 0 {
                    let h = totalMin / 60, m = totalMin % 60
                    let label = h > 0 ? "\(h)h \(m)m" : "\(m)m"
                    StatTile(value: label, label: "On Route")
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Map Section

    private var mapSection: some View {
        Section {
            Map(position: .constant(mapCameraPosition)) {
                ForEach(geocodedStops, id: \.id) { stop in
                    let isDone = stop.actualMinutes > 0 || !stop.completedServiceIDs.isEmpty
                    Annotation("", coordinate: CLLocationCoordinate2D(
                        latitude: stop.latitude,
                        longitude: stop.longitude
                    )) {
                        recapPin(isDone: isDone)
                    }
                }
            }
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous))
            .allowsHitTesting(false)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        }
        .listRowBackground(PlowRColor.surface)
    }

    private func recapPin(isDone: Bool) -> some View {
        ZStack {
            Circle()
                .fill(isDone ? PlowRColor.Status.done.fill : PlowRColor.Status.neutral.fill)
                .frame(width: 20, height: 20)
                .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1)
            Image(systemName: isDone ? "checkmark" : "minus")
                .font(.system(size: 8, weight: .bold))
                // Readable on each fill in both modes (white measured ~2:1).
                .foregroundStyle(isDone ? PlowRColor.onBrand : PlowRColor.ink)
        }
    }

    // MARK: - Stop Row

    /// GPS's time on site at each stop this run, by stop ID (the oldest
    /// record of a stop, as ServiceLog.runRecord picks).
    private var timesOnSite: [UUID: TimeInterval] {
        ServiceLog.timesOnSite(runRecords)
    }

    /// Whether Record Services can save for `stop`: it needs the stop's
    /// client. A custom stop, or one whose client is gone, would open a form
    /// whose Save can't be tapped, so its row isn't a button.
    private func canRecordServices(at stop: RouteStop) -> Bool {
        !stop.isCustomStop && allClients.contains { $0.id == stop.clientID }
    }

    @ViewBuilder
    private func stopRow(_ stop: RouteStop, index: Int, completed: Bool,
                         onSite: [UUID: TimeInterval] = [:]) -> some View {
        if canRecordServices(at: stop) {
            Button {
                editingStop = stop
            } label: {
                stopRowContent(stop, completed: completed, onSite: onSite, canRecord: true)
            }
            .buttonStyle(.plain)
        } else {
            stopRowContent(stop, completed: completed, onSite: onSite, canRecord: false)
                .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func stopRowContent(_ stop: RouteStop, completed: Bool, onSite: [UUID: TimeInterval],
                                canRecord: Bool) -> some View {
        let large = typeSize.isAccessibilitySize
        let mark = ZStack {
            Circle()
                .fill(completed ? PlowRColor.Status.done.soft : PlowRColor.raised)
                .frame(width: 32, height: 32)
            Image(systemName: completed ? "checkmark" : "minus")
                .font(.caption.weight(.bold))
                .foregroundStyle(completed ? PlowRColor.Status.done.text : PlowRColor.inkSecondary)
        }
        let main = VStack(alignment: .leading, spacing: 2) {
            Text(stop.clientName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            if !stop.clientAddress.isEmpty {
                Text(stop.clientAddress)
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .lineLimit(large ? nil : 1)
            }
            // Can't Service on this run only, never an older run's reason.
            if !completed, let line = CantService.recapLine(reason: stop.cantServiceReason,
                                                            at: stop.cantServiceAt, runStartedAt: runStartedAt) {
                Text(line)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PlowRColor.Status.owed.text)
            }
            if !canRecord {
                Text("No client on file, so no services to record.")
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
        }
        let details = VStack(alignment: typeSize.trailingColumnAlignment, spacing: 2) {
            if !stop.completedServiceIDs.isEmpty {
                Text("\(stop.completedServiceIDs.count) service\(stop.completedServiceIDs.count == 1 ? "" : "s")")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PlowRColor.Status.done.text)
            } else {
                Text("No services")
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            if stop.actualMinutes > 0 {
                Text("\(stop.actualMinutes) min")
                    .font(.caption2)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            // GPS's time at the job site, once it has seen the crew
            // arrive and leave (a departure seen later shows then).
            if completed, let onSite = onSite[stop.id] {
                Text(ProofOfService.onSiteListText(onSite))
                    .font(.caption2)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
        }
        // Only on a row that opens Record Services.
        let pencil = Image(systemName: "pencil.circle")
            .foregroundStyle(PlowRColor.brand.opacity(0.7))
            .font(.subheadline)
            .opacity(canRecord ? 1 : 0)
            .accessibilityHidden(!canRecord)
        // Large text: the pencil sits on the mark's line, so the name,
        // address and services get the full width.
        if large {
            VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                HStack {
                    mark
                    Spacer(minLength: 0)
                    pencil
                }
                main
                details
            }
            .padding(.vertical, 2)
        } else {
            HStack(spacing: 12) {
                mark
                main
                Spacer()
                details
                pencil
            }
            .padding(.vertical, 2)
        }
    }
}

/// What End Route asks when the run hasn't reached every stop: how many
/// aren't done, naming up to three of their clients.
nonisolated enum EndRouteCheck {
    static func title(notDone count: Int) -> String {
        "End route with \(count) \(count == 1 ? "stop" : "stops") not done?"
    }

    static func message(names: [String]) -> String {
        let shown = Array(names.prefix(3))
        let more = names.count - shown.count
        let list = OneTapServices.englishList(more > 0 ? shown + ["\(more) more"] : shown)
        return "\(list) \(names.count == 1 ? "isn't" : "aren't") done yet."
    }
}
