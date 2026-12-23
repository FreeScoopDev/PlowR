import SwiftData
import SwiftUI

/// A helper running a route: the stop they are at, Done and Record Job, and
/// what happened at each stop so far. On the helper's own store and route
/// store only. No price, map, or template texts.
struct CrewRunView: View {
    let sync: CrewHelperSync
    let store: ActiveRouteStore
    let company: String?
    /// The run is to end here: the recap opens (`CrewRoutesStack`).
    let onEnd: () -> Void

    @Query(sort: \ServiceItem.sortOrder) private var services: [ServiceItem]
    @State private var message: CrewRunMessage?
    @State private var askingToEnd = false
    @State private var askingBelowTrigger: StopRef?
    /// Siri asked for a text to the client at this stop.
    @State private var textStop: TextRef?
    /// Said once the sheet it came from has closed: iOS won't show an alert
    /// over a sheet.
    @State private var messageAfterSheet: CrewRunMessage?
    @State private var shownUndo: ActiveRouteStore.UndoOffer?
    @State private var lockedOut = false

    /// The stop a question was asked about, not a model that may go.
    private struct StopRef: Identifiable {
        let id: UUID
        let name: String
    }

    private struct TextRef: Identifiable {
        let id: UUID
        let phone: String
    }

    private var isPresentingSomething: Bool {
        message != nil || askingToEnd || askingBelowTrigger != nil || sync.outbox.openReason != nil || sync.outbox.openJob != nil
            || textStop != nil
    }

    var body: some View {
        List {
            if let stop = store.currentStop {
                Section {
                    Text(CrewRunCopy.stop(store.currentStopIndex + 1, of: store.sortedStops.count))
                        .font(PlowRFont.number)
                        .foregroundStyle(PlowRColor.brand)
                }
                .listRowBackground(PlowRColor.surface)
                CrewStopSections(stop: CrewStopFacts(stop, services: services,
                                                     canCall: { MapLinks.canCall(phone: $0) },
                                                     canText: MessageComposer.canSendText))
            } else if store.isActive {
                Section {
                    Label(CrewRunCopy.allStopsDone, systemImage: PlowRSymbol.complete.name)
                        .font(PlowRFont.title)
                        .foregroundStyle(PlowRColor.Status.done.text)
                }
                .listRowBackground(PlowRColor.surface)
            }
            stops
        }
        .plowRGrouped()
        .navigationTitle(store.isActive ? store.progress.routeName : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let stop = store.currentStop {
                ToolbarItem(placement: .primaryAction) { more(stop) }
            }
        }
        .safeAreaInset(edge: .bottom) { pinned }
        .task(id: store.undoOffer) { await followUndo() }
        .onAppear {
            store.sceneBecameActive()
            openRequestedText()
        }
        .onChange(of: RouteSessionManager.shared.textRequest) { openRequestedText() }
        .onChange(of: isPresentingSomething) { openRequestedText() }
        // Nothing is recorded by it, and nothing is typed in it for them.
        .sheet(item: $textStop) { MessageComposer(recipients: [$0.phone], body: "") { _ in textStop = nil } }
        #if DEBUG
        .task { await showSampleJob() }
        #endif
        .modifier(alerts)
        .sheet(item: Binding(get: { sync.outbox.openReason }, set: { sync.outbox.openReason = $0 }), onDismiss: sayAfterSheet) { open in
            CantServiceSheet(clientName: open.clientName, draft: open.draft,
                             footer: CrewRunCopy.cantServiceNote(company: company),
                             changed: { open.draft = CantService.Draft(stopID: open.id, preset: $0, note: $1) },
                             save: { cantService(open, preset: $0, note: $1) })
        }
        .sheet(item: Binding(get: { sync.outbox.openJob }, set: { sync.outbox.openJob = $0 }), onDismiss: sayAfterSheet) { open in
            CrewRecordJobView(form: Binding(get: { open.form }, set: { open.form = $0 }), opened: open.opened, company: company,
                              clientName: open.clientName, isReceived: open.isReceived, outbox: sync.outbox) { form in
                let outcome = CrewJobSaving.save(form, in: open, store: store, outbox: sync.outbox)
                // With the run over, the routes' own alert says it.
                if store.isActive, outcome == .stopChanged || outcome == .stopDone { messageAfterSheet = .after(outcome) }
                return outcome
            }
        }
    }

    private var alerts: CrewRunAlerts {
        CrewRunAlerts(store: store, company: company, entered: store.jobsEntered(in: sync.outbox),
                      isBusy: isPresentingSomething, message: $message, askingToEnd: $askingToEnd, onEnd: onEnd)
    }

    /// The stops ahead with a job entered and not done, in the route's order.
    private var entered: [RouteStop] { store.stopsEntered(in: sync.outbox) }

    // MARK: The stops

    private var stops: some View {
        let entries = sync.outbox.entries()
        let run = store.runID?.uuidString
        let reports = Dictionary(entries.compactMap(\.report).filter { $0.runID == run }.map { ($0.stopID, $0) },
                                 uniquingKeysWith: { first, _ in first })
        let entered = Set(entered.map(\.id))
        return Section(title: "Stops") {
            ForEach(Array(store.sortedStops.enumerated()), id: \.element.id) { index, stop in
                let report = reports[stop.id.uuidString]
                HStack(alignment: .firstTextBaseline, spacing: PlowRLayout.space3) {
                    Text(verbatim: "\(index + 1)")
                        .font(PlowRFont.number)
                        .foregroundStyle(index == store.currentStopIndex ? PlowRColor.brand : PlowRColor.inkSecondary)
                        .frame(minWidth: 24, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stop.clientName)
                            .font(index == store.currentStopIndex ? .headline : .body)
                            .foregroundStyle(PlowRColor.ink)
                        if entered.contains(stop.id) {
                            Text(CrewRunCopy.entered).font(.subheadline).foregroundStyle(PlowRColor.ink)
                        } else if report != nil || index < store.currentStopIndex {
                            let result = CrewStopResult(report)
                            Text(result.text)
                                .font(.subheadline)
                                .foregroundStyle(result.isDone ? PlowRColor.Status.done.text : PlowRColor.inkSecondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(index == store.currentStopIndex ? .isSelected : [])
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: The buttons

    private func more(_ stop: RouteStop) -> some View {
        Menu {
            // Not beside work entered here, as on the business's screen.
            if work(at: stop).mayPass, !isWithBusiness(stop) {
                Button {
                    sync.outbox.openReason = CrewReasonAtStop(stopID: stop.id, run: store.runID, clientName: stop.clientName,
                                                              draft: sync.outbox.unsavedReason?.id == stop.id
                                                                  ? sync.outbox.unsavedReason?.draft : nil)
                } label: {
                    Label(CrewRunCopy.cantService, systemImage: PlowRSymbol.cantService.name)
                }
                Button {
                    askingBelowTrigger = StopRef(id: stop.id, name: stop.clientName)
                } label: {
                    Label(CrewRunCopy.belowTrigger, systemImage: "arrow.down.circle")
                }
            }
            Button(role: .destructive) { askingToEnd = true } label: {
                Label(CrewRunCopy.endRoute, systemImage: "flag.checkered")
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .confirmationDialog(CrewRunCopy.belowTriggerTitle, isPresented: Binding(
            get: { askingBelowTrigger != nil }, set: { if !$0 { askingBelowTrigger = nil } }
        ), titleVisibility: .visible, presenting: askingBelowTrigger) { asked in
            Button(CrewRunCopy.markBelowTrigger) { say(store.passCurrentStop(expecting: asked.id)) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(CrewRunCopy.belowTriggerText)
        }
    }

    private func work(at stop: RouteStop) -> CrewVisitWork {
        CrewVisitWork(at: stop, run: store.runID, startedAt: store.stopStartedAt, outbox: sync.outbox)
    }

    /// Its job is with the business: it opens to look at, and the route goes on.
    private func isWithBusiness(_ stop: RouteStop) -> Bool { sync.outbox.isWithBusiness(stop.id, run: store.runID) }

    private var pinned: some View {
        VStack(spacing: PlowRLayout.space2) {
            if let offer = shownUndo {
                UndoBar(title: "Completed \(offer.clientName)", systemImage: PlowRSymbol.complete.name,
                        accessibilityLabel: "Undo completing \(offer.clientName)") { undo(offer) }
            }
            if let stop = store.currentStop {
                let named = CrewDoneButton.services(at: stop, work: work(at: stop), catalog: services)
                let isWithBusiness = isWithBusiness(stop)
                if isWithBusiness {
                    Text(CrewRunCopy.received(company: company))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.ink)
                } else if entered.contains(where: { $0.id == stop.id }) {
                    Text(CrewRunCopy.entered)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.ink)
                }
                Button {
                    open(stop)
                } label: {
                    Label(CrewRunCopy.recordJob, systemImage: PlowRSymbol.logWork.name)
                }
                .buttonStyle(.plowRSecondary)
                Group {
                    if isWithBusiness {
                        // Nothing is recorded by it (`CrewRecorder.pass`).
                        Button { say(store.passCurrentStop(expecting: stop.id)) } label: {
                            Label(CrewRunCopy.goOn, systemImage: "arrow.right")
                        }
                    } else {
                        Button { done(stop.id, recording: named) } label: { doneLabel(named.map(\.name)) }
                    }
                }
                .buttonStyle(.plowRAction)
                .disabled(lockedOut)
            } else if store.isActive {
                Button(action: onEnd) { Label(CrewRunCopy.endRoute, systemImage: "flag.checkered") }
                    .buttonStyle(.plowRAction)
            }
        }
        .padding(.horizontal, PlowRLayout.space4)
        .padding(.vertical, PlowRLayout.space3)
        .background(PlowRColor.ground)
        // Disabled for a moment after the route moves on: a bounced tap
        // never completes the next stop.
        .task(id: store.completionLockout) {
            let wait = store.completionLockout.remaining(at: store.currentTime)
            lockedOut = wait > 0
            guard wait > 0 else { return }
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            lockedOut = false
        }
    }

    /// As many names as fit on one line; VoiceOver reads every one.
    @ViewBuilder
    private func doneLabel(_ names: [String]) -> some View {
        let titles = CrewDoneButton.titles(names)
        ViewThatFits(in: .horizontal) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Label(title, systemImage: PlowRSymbol.complete.name)
                    .lineLimit(1)
                    .minimumScaleFactor(index == titles.count - 1 ? 0.5 : 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(names.isEmpty ? "Done" : OneTapServices.doneAccessibilityLabel(names))
    }

    // MARK: What the taps do

    private func say(_ result: ActiveRouteStore.CompletionResult) {
        message = CrewRunMessage.after(result)
        switch result {
        case .advanced, .finishedLastStop: Haptics.success()
        case .notRecorded, .stopChanged: Haptics.warning()
        case .noActiveRoute, .allStopsAlreadyDone, .longRunQuestionOpen, .tooSoon: break
        }
    }

    private func done(_ stopID: UUID, recording named: [ServiceItem]) {
        say(store.completeCurrentStop(expecting: stopID, recordingServices: named.map(\.id.uuidString),
                                      guardingRepeat: true))
    }

    private func open(_ stop: RouteStop) {
        sync.outbox.openJob = CrewJobAtStop(at: stop, run: store.runID, catalog: services, outbox: sync.outbox)
    }

    /// Siri's "Notify next client": an empty text to the client they are on
    /// the way to, once nothing else is up (`NotifyNextAction.stopToOpen`).
    private func openRequestedText() {
        guard let request = RouteSessionManager.shared.textRequest, !isPresentingSomething, !store.isLongRunQuestionOpen else { return }
        RouteSessionManager.shared.textRequest = nil
        guard MessageComposer.canSendText, let stop = NotifyNextAction.stopToOpen(request, in: store) else { return }
        textStop = TextRef(id: stop.id, phone: stop.clientPhone)
    }

    private func cantService(_ stop: CrewReasonAtStop, preset: String, note: String) {
        let result = store.skipCurrentStop(expecting: stop.id, reason: CantService.reason(preset: preset, note: note))
        // Not skipped: what was picked and typed is there when it is opened again.
        stop.draft = CantService.Draft(stopID: stop.id, preset: preset, note: note)
        sync.outbox.unsavedReason = result == .notRecorded || result == .longRunQuestionOpen ? stop : nil
        messageAfterSheet = CrewRunMessage.after(result)
        if result == .stopChanged || result == .allStopsAlreadyDone {
            messageAfterSheet = .reasonLost(name: stop.clientName, isDone: sync.outbox.isDone(stop.id, run: stop.run))
        }
    }

    private func sayAfterSheet() {
        guard let next = messageAfterSheet else { return }
        messageAfterSheet = nil
        message = next
    }

    private func undo(_ offer: ActiveRouteStore.UndoOffer) {
        let result = store.undoLastCompletion(expecting: offer.stopID, guardingRepeat: true)
        if result == .tooSoon { return }
        shownUndo = nil
        let refusal: String
        switch result {
        case .tooSoon: return
        case .undone: return Haptics.success()
        case .expired: refusal = "Too late to undo."
        case .recordChanged: refusal = "Can't undo: work was saved on that stop since."
        case .stopChanged, .nothingToUndo: refusal = "Can't undo: the route has moved on."
        }
        Haptics.warning()
        AccessibilityNotification.Announcement(refusal).post()
    }

    /// Shows the Undo bar for as long as the store allows an undo.
    private func followUndo() async {
        guard let offer = store.undoOffer else {
            shownUndo = nil
            return
        }
        let wait = offer.expiresAt.timeIntervalSince(store.currentTime)
        guard wait > 0 else {
            shownUndo = nil
            return
        }
        if shownUndo != offer {
            AccessibilityNotification.Announcement("Completed \(offer.clientName). Undo available.").post()
        }
        shownUndo = offer
        do { try await Task.sleep(for: .seconds(wait)) } catch { return }
        if shownUndo == offer { shownUndo = nil }
        store.undoWindowEnded()
    }

    #if DEBUG
    /// The sample state of Record Job, once this screen has settled.
    private func showSampleJob() async {
        guard CrewHelperDemo.current?.takeJob() == true else { return }
        try? await Task.sleep(for: .milliseconds(800))
        if let stop = store.currentStop { open(stop) }
    }
    #endif
}

/// The run screen's alerts, one at a time and never over a sheet.
private struct CrewRunAlerts: ViewModifier {
    let store: ActiveRouteStore
    let company: String?
    /// The entered jobs End Route would drop.
    let entered: CrewEnteredJobs
    /// Something is up already.
    let isBusy: Bool
    @Binding var message: CrewRunMessage?
    @Binding var askingToEnd: Bool
    let onEnd: () -> Void

    func body(content: Content) -> some View {
        content
            .alert(message?.title ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } }),
                   presenting: message) { shown in
                // Said, so the change under the last tap is seen too.
                Button("OK", role: .cancel) { if shown == .routeChanged { store.markCurrentStopSeen() } }
            } message: { shown in
                Text(shown.text(company: company, behind: entered.behind, removed: entered.removed, tooLate: entered.tooLate,
                                late: entered.late))
            }
            // The business took away the stop the helper was at. Siri and
            // Control Center complete nothing until this is answered.
            .alert(CrewRunMessage.routeChanged.title, isPresented: Binding(
                get: { store.stopChangedUnseen && !store.isLongRunQuestionOpen && !isBusy }, set: { _ in }
            )) {
                Button("OK", role: .cancel) { store.markCurrentStopSeen() }
            } message: {
                Text(CrewRunMessage.routeChanged.text(company: company, behind: entered.behind, removed: entered.removed,
                                                      tooLate: entered.tooLate, late: entered.late))
            }
            // Control Center's Complete Stop, when it couldn't complete the stop.
            .alert("Complete Stop", isPresented: Binding(
                get: { RouteSessionManager.shared.completeStopMessage != nil && !isBusy && !store.isLongRunQuestionOpen
                    && !store.stopChangedUnseen },
                set: { if !$0 { RouteSessionManager.shared.completeStopMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(RouteSessionManager.shared.completeStopMessage ?? "")
            }
            .alert("Route Still Running", isPresented: Binding(
                get: { store.isLongRunQuestionOpen && !isBusy }, set: { _ in }
            )) {
                Button("Continue") { store.continueLongRun() }
                Button("End Route", role: .destructive, action: onEnd)
            } message: {
                Text(CrewRunCopy.longRunText(runStartedAt: store.runStartedAt ?? .now, entered: entered.ahead,
                                             behind: entered.behind, removed: entered.removed, tooLate: entered.tooLate,
                                             late: entered.late))
            }
            .alert(CrewRunCopy.endTitle, isPresented: $askingToEnd) {
                Button(CrewRunCopy.endRoute, role: .destructive, action: onEnd)
                Button(CrewRunCopy.keepGoing, role: .cancel) {}
            } message: {
                Text(CrewRunCopy.endText(notDone: store.stopsAhead.map(\.clientName), entered: entered.ahead,
                                         behind: entered.behind, removed: entered.removed, tooLate: entered.tooLate,
                                         late: entered.late))
            }
    }
}
