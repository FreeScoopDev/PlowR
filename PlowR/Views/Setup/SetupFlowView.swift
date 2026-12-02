import CoreLocation
import PhotosUI
import SwiftData
import SwiftUI
import UserNotifications

/// First-run setup for a new business (FirstRun): the business, what it
/// does, its sales tax, alerts and location (each asked with why), then
/// what's free and what PlowR Pro adds. Every step can be skipped except the
/// alerts step: its Continue always goes on to the system's permission
/// requests (App Review 5.1.1(iv)), and the answer to those is the user's.
/// Every step after the first has Back, which keeps every answer. Skip
/// keeps what was typed on screen but saves nothing from that step unless
/// Continue is tapped on it later (FirstRun.toSave). Not Now on the last
/// step saves what was given and opens the app.
struct SetupFlowView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(\.modelContext) private var modelContext
    let onFinish: () -> Void
    /// Restore from a Backup File, offered on the first step: leaves setup
    /// before it adds anything (RestoreBackupView's `setup`).
    /// It's handed what was typed so far, which a restore drops (FirstRun.leave).
    var onRestore: ((FirstRun.Answers) -> Void)?

    private enum Step: Int, CaseIterable {
        case business, services, tax, alerts, pro

        /// The answers this step takes, if any.
        var part: FirstRun.Part? {
            switch self {
            case .business: .business
            case .services: .services
            case .tax: .tax
            case .alerts, .pro: nil
            }
        }
    }

    @State private var step: Step = .business
    @State private var answers = FirstRun.Answers()
    /// Steps skipped: their answers stay on screen but aren't saved
    /// (FirstRun.toSave). Continue on one takes it out.
    @State private var skipped: Set<FirstRun.Part> = []
    @State private var logoItem: PhotosPickerItem?
    @State private var logoImage: Image?
    // Made once the view is up: a @State default is built again on every
    // re-render of the screen above, and this holds a location manager.
    @State private var permissions: SetupPermissions?
    /// The free trial this Apple Account can still have ("a month"), or nil
    /// (an earlier subscriber can't): decides the Pro step's wording.
    @State private var trialLength: String?
    @State private var showingPaywall = false
    /// The alerts step is asking: Continue waits for the system's answers.
    @State private var asking = false

    var body: some View {
        VStack(spacing: 0) {
            progress
                .padding(.top, PlowRLayout.space4)
            ScrollView {
                VStack(alignment: .leading, spacing: PlowRLayout.space4) {
                    switch step {
                    case .business: businessStep
                    case .services: servicesStep
                    case .tax: taxStep
                    case .alerts: alertsStep
                    case .pro: proStep
                    }
                }
                .padding(PlowRLayout.space4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            buttons
                .padding(PlowRLayout.space4)
        }
        .background(PlowRColor.ground.ignoresSafeArea())
        .tint(PlowRColor.brand)
        .sheet(isPresented: $showingPaywall, onDismiss: finish) { ProPaywallView() }
        .onChange(of: logoItem) { _, item in
            Task {
                if let original = try? await item?.loadTransferable(type: Data.self),
                   // Without its location, at most PhotoSize's logo size.
                   let data = await Task.detached(operation: { PhotoSize.shrunk(original, .logo) }).value {
                    answers.logoData = data
                    if let uiImage = UIImage(data: data) { logoImage = Image(uiImage: uiImage) }
                }
            }
        }
        .task {
            let made = permissions ?? SetupPermissions()
            permissions = made
            await made.refresh()
            trialLength = await Subscription.freeTrialLength()
        }
    }

    // MARK: - Steps

    private var businessStep: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space4) {
            heading("Welcome to PlowR",
                    "A few quick questions to set up your business. Skip anything; it's all in Settings later.")
            field("Business name") {
                TextField("e.g. Summit Ridge Grounds", text: $answers.companyName)
                    .textContentType(.organizationName)
                    .submitLabel(.done)
            }
            field("Mailing address (optional)") {
                TextField("Where clients mail a check", text: $answers.address, axis: .vertical)
                    .lineLimit(2...4)
                    .textContentType(.fullStreetAddress)
            }
            PhotosPicker(selection: $logoItem, matching: .images) {
                HStack(spacing: PlowRLayout.space3) {
                    Group {
                        if let logoImage {
                            logoImage.resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo.badge.plus")
                                .font(.title2)
                                .foregroundStyle(PlowRColor.brand)
                        }
                    }
                    .frame(width: 56, height: 56)
                    .background(PlowRColor.raised)
                    .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(logoImage == nil ? "Add your logo" : "Change logo")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(PlowRColor.ink)
                        Text("It goes on your proposals and invoices.")
                            .font(.caption)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
                .frame(minHeight: PlowRLayout.minTapTarget)
            }
            .buttonStyle(.plain)
        }
    }

    private var servicesStep: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space4) {
            heading("What do you do?",
                    "Pick any. PlowR adds the usual services and prices for each; change them in Settings → Service Catalog.")
            ForEach(ServiceCatalog.standardCategories) { category in
                let on = answers.categories.contains(category.key)
                Button {
                    if on { answers.categories.remove(category.key) } else { answers.categories.insert(category.key) }
                } label: {
                    HStack(spacing: PlowRLayout.space3) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(on ? PlowRColor.brand : PlowRColor.inkSecondary)
                        Text(category.label)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(PlowRColor.ink)
                        Spacer()
                    }
                    .padding(PlowRLayout.space4)
                    .frame(minHeight: PlowRLayout.gloveTapTarget)
                    .background(PlowRColor.surface,
                                in: RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous)
                        .strokeBorder(on ? PlowRColor.brand : PlowRColor.line, lineWidth: on ? 2 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private var taxStep: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space4) {
            heading("Sales tax",
                    "The rate PlowR puts on new invoices and proposals. Leave it at 0 if you don't charge tax; you can change it on any document, and mark a client tax exempt.")
            field("Default tax rate (%)") {
                TextField("0", text: $answers.taxRate)
                    .keyboardType(.decimalPad)
            }
            if Proposal.readTaxRate(answers.taxRate) == nil {
                Text("Enter a rate from 0 to 100.")
                    .font(.caption)
                    .foregroundStyle(PlowRColor.Status.overdue.text)
            }
            Text("Not sure what to charge? Many states tax snow removal or landscaping; check with your accountant.")
                .font(.footnote)
                .foregroundStyle(PlowRColor.inkSecondary)
        }
    }

    private var alertsStep: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space4) {
            heading("Stay a step ahead", "Two things PlowR can do for you. Continue asks for each; you can change either in the Settings app.")
            permissionRow(symbol: "bell.badge.fill", title: "Alerts",
                          detail: "A heads-up the evening before bad weather is forecast, and a reminder when an invoice goes overdue.",
                          state: permissions?.notifications ?? .undecided)
            permissionRow(symbol: "location.fill", title: "Your location",
                          detail: "Today's weather on Home, and arrival times to your stops when you run a route.",
                          state: permissions?.location ?? .undecided)
        }
    }

    private var proStep: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space4) {
            heading("Free to start", "PlowR is free for up to \(Access.freeClientLimit) clients and one route, for as long as you like.")
            PlowRCard {
                VStack(alignment: .leading, spacing: PlowRLayout.space3) {
                    Label("PlowR Pro", systemImage: PlowRSymbol.pro.name)
                        .font(PlowRFont.title)
                        .foregroundStyle(PlowRColor.brand)
                    ForEach(Self.proFeatures, id: \.self) { feature in
                        Label {
                            Text(feature).foregroundStyle(PlowRColor.ink)
                        } icon: {
                            Image(systemName: PlowRSymbol.complete.name).foregroundStyle(PlowRColor.brand)
                        }
                        .font(.subheadline)
                    }
                    Text((trialLength.map { "Free for \($0) to start. " } ?? "")
                         + "Cancel any time in the App Store; nothing you've made is ever deleted.")
                        .font(.footnote)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                .padding(PlowRLayout.space4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// What Pro adds: the paywall's own list (ProPitch), so the two can't
    /// drift. Never the price, which Apple's paywall shows.
    static var proFeatures: [String] { ProPitch.features.map(\.text) }

    // MARK: - Pieces

    private var progress: some View {
        HStack(spacing: PlowRLayout.space1) {
            ForEach(Step.allCases, id: \.self) { s in
                Capsule()
                    .fill(s.rawValue <= step.rawValue ? PlowRColor.brand : PlowRColor.line)
                    .frame(height: 4)
            }
        }
        .padding(.horizontal, PlowRLayout.space4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")
    }

    private var buttons: some View {
        VStack(spacing: PlowRLayout.space2) {
            // Every step after the first, the Pro step too: what was
            // answered stays as it was.
            if step != .business {
                Button { back() } label: {
                    Label("Back", systemImage: "chevron.left")
                        .font(.body.weight(.semibold))
                        .frame(minHeight: PlowRLayout.minTapTarget)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(asking)
            }
            if step == .pro {
                Button { showingPaywall = true } label: {
                    Text(trialLength.map { "Try Pro Free for \($0)" } ?? "See PlowR Pro")
                }
                    .buttonStyle(.plowRAction)
                Button("Not Now") { finish() }
                    .font(.body.weight(.semibold))
                    .frame(minHeight: PlowRLayout.minTapTarget)
            } else if step == .alerts {
                // No Skip here: this explains the requests that follow, and
                // always goes on to them. Declining is the system dialog's.
                Button {
                    guard !asking else { return }
                    asking = true
                    Task {
                        await permissions?.askForAll()
                        asking = false
                        advance()
                    }
                } label: { Text("Continue") }
                    .buttonStyle(.plowRAction)
                    .disabled(asking)
            } else {
                Button { advance() } label: { Text("Continue") }
                    .buttonStyle(.plowRAction)
                    .disabled(step == .tax && Proposal.readTaxRate(answers.taxRate) == nil)
                Button("Skip") { skip() }
                    .font(.body.weight(.semibold))
                    .frame(minHeight: PlowRLayout.minTapTarget)
                if step == .business, let onRestore {
                    Button { onRestore(answers) } label: {
                        Label("Restore from a Backup File", systemImage: "arrow.counterclockwise.circle")
                    }
                    .font(.body.weight(.semibold))
                    .frame(minHeight: PlowRLayout.minTapTarget)
                }
            }
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space2) {
            Text(title)
                .font(PlowRFont.screenTitle)
                .foregroundStyle(PlowRColor.ink)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.body)
                .foregroundStyle(PlowRColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
            Text(label)
                .font(PlowRFont.label)
                .textCase(.uppercase)
                .foregroundStyle(PlowRColor.inkSecondary)
            content()
                .font(.title3)
                .padding(PlowRLayout.space3)
                .frame(minHeight: PlowRLayout.gloveTapTarget)
                .background(PlowRColor.surface,
                            in: RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous)
                    .strokeBorder(PlowRColor.line))
        }
    }

    private func permissionRow(symbol: String, title: String, detail: String,
                               state: SetupPermissions.State) -> some View {
        PlowRCard {
            HStack(alignment: .top, spacing: PlowRLayout.space3) {
                IconRow(alignment: .top) {
                    IconBadge(systemImage: symbol, size: 40)
                } content: {
                    VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                        Text(title).font(.body.weight(.semibold)).foregroundStyle(PlowRColor.ink)
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(PlowRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        switch state {
                        case .undecided:
                            EmptyView()
                        case .allowed:
                            StatusChip("On", systemImage: PlowRSymbol.complete.name, status: .done)
                        case .declined:
                            StatusChip("Off: change it in the Settings app", status: .neutral)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(PlowRLayout.space4)
        }
    }

    // MARK: - Moving on

    /// Continue: this step's answers count again, even if it was skipped
    /// before.
    private func advance() {
        if let part = step.part { skipped.remove(part) }
        moveOn()
    }

    private func moveOn() {
        guard let next = Step(rawValue: step.rawValue + 1) else { return finish() }
        withAnimation { step = next }
    }

    private func back() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        withAnimation { step = previous }
    }

    /// Skip: what was typed stays on screen, but this step's part isn't
    /// saved unless Continue is tapped on it later (FirstRun.toSave).
    private func skip() {
        if let part = step.part { skipped.insert(part) }
        moveOn()
    }

    private func finish() {
        FirstRun.leave(.finished(FirstRun.toSave(answers, skipped: skipped)), operatorID: authManager.userID,
                       in: modelContext)
        onFinish()
    }
}

/// Notifications and location, asked from setup with a reason beside each.
/// Location is While Using here: the route screen asks for Always when a
/// route needs it, and says why there (RouteGPS).
@MainActor @Observable
final class SetupPermissions: NSObject, CLLocationManagerDelegate {
    /// `nonisolated`: `requests` compares states off the main actor, where a
    /// main-actor Equatable conformance can't be used (a Release build warned).
    nonisolated enum State { case undecided, allowed, declined }

    var notifications: State = .undecided
    var location: State = .undecided
    private let manager = CLLocationManager()
    private var answered: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        location = Self.state(manager.authorizationStatus)
    }

    func refresh() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notifications = Self.state(settings.authorizationStatus)
        location = Self.state(manager.authorizationStatus)
    }

    func askForNotifications() async {
        await NotificationService.shared.requestAuthorization()
        await refresh()
    }

    /// Which requests Continue makes: what is still undecided, alerts first.
    nonisolated enum Request { case notifications, location }

    nonisolated static func requests(notifications: State, location: State) -> [Request] {
        (notifications == .undecided ? [.notifications] : [])
            + (location == .undecided ? [.location] : [])
    }

    /// The alerts step's Continue: each system request still to be made, one
    /// after the other, returning once the user has answered the last.
    func askForAll() async {
        await refresh()
        for request in Self.requests(notifications: notifications, location: location) {
            switch request {
            case .notifications: await askForNotifications()
            case .location: await askForLocation()
            }
        }
    }

    /// Returns once the system's dialog is answered.
    func askForLocation() async {
        // Nothing would answer if Location Services are off or the app isn't
        // in front (iOS drops the request), and Continue would wait forever.
        guard answered == nil, manager.authorizationStatus == .notDetermined,
              UIApplication.shared.applicationState == .active,
              await Task.detached(operation: { CLLocationManager.locationServicesEnabled() }).value
        else { return }
        guard manager.authorizationStatus == .notDetermined else { return }
        await withCheckedContinuation { answered = $0; manager.requestWhenInUseAuthorization() }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.location = Self.state(status)
            if status != .notDetermined {
                self.answered?.resume()
                self.answered = nil
            }
        }
    }

    nonisolated static func state(_ status: UNAuthorizationStatus) -> State {
        switch status {
        case .notDetermined: .undecided
        case .denied: .declined
        default: .allowed
        }
    }

    nonisolated static func state(_ status: CLAuthorizationStatus) -> State {
        switch status {
        case .notDetermined: .undecided
        case .denied, .restricted: .declined
        default: .allowed
        }
    }
}
