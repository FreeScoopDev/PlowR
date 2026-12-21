import SwiftUI
import UIKit

/// Where a crew invite opens: the join screen in a window of its own, over
/// whatever is on screen (the sign-in screen, first-run setup, an open
/// sheet), the way a request link does (`LeadRequestWindow`). With crew
/// sharing off it is instead the "Update PlowR" alert, the one crew string
/// a release build shows. Both wait while Delete Everything covers the app
/// or a Remove from This Device is pending (`ContentView` says when).
@MainActor
@Observable
final class CrewJoinWindow: NSObject, UIAdaptivePresentationControllerDelegate {
    static let shared = CrewJoinWindow()

    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private var model: CrewJoinModel?
    /// The window the invite arrived in, where the join window opens (an
    /// iPad may have several).
    @ObservationIgnored private weak var preferredScene: UIWindowScene?
    @ObservationIgnored private var closing = false
    /// What is owed and what is up. Observed: when it changes, ContentView
    /// asks again (`showIfDue`).
    private(set) var queue = CrewWindowQueue()

    /// Whether the window is up.
    var isShowing: Bool { queue.showing != .none }

    /// The scene an invite arrived in.
    func prefer(_ scene: UIWindowScene?) {
        if let scene { preferredScene = scene }
    }

    /// With crew sharing off: the alert is owed, and shown when it can be.
    func askToUpdate(in scene: UIWindowScene?) {
        prefer(scene)
        queue.askToUpdate()
    }

    /// Shows what is owed, if anything: the update alert, or the join
    /// screen for the invite waiting for Join. A join screen for another
    /// invite than the one now waiting closes, and the new one opens after.
    func showIfDue(sync: CrewHelperSync, businessSignedIn: Bool, businessRouteRunning: @escaping () -> Bool,
                   setRole: @escaping (String) -> Void) {
        // Without a scene nothing can show: what is owed stays owed.
        guard !closing, scene != nil else { return }
        switch queue.next(waiting: sync.invite, joining: model?.step == .joining) {
        case .nothing:
            return
        case .replace:
            close()
        case .showUpdateAlert:
            showUpdateAlert()
        case .showJoin(let invite):
            let model = CrewJoinModel(invite: invite, sync: sync, businessSignedIn: businessSignedIn,
                                      businessRouteRunning: businessRouteRunning, setRole: setRole)
            #if DEBUG
            let joinsAtOnce = CrewHelperDemo.current?.joinsAtOnce ?? false
            #else
            let joinsAtOnce = false
            #endif
            show(model, joinsAtOnce: joinsAtOnce)
        }
    }

    private var scene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let preferredScene, scenes.contains(preferredScene) { return preferredScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    private func show(_ model: CrewJoinModel, joinsAtOnce: Bool) {
        guard let scene else {
            queue.finished()
            return
        }
        // A screen that was replaced may still finish its look: it closes
        // only itself, never the screen that replaced it.
        model.onClose = { [weak self, weak model] in
            guard let self, let model, self.model === model else { return }
            self.close()
        }
        self.model = model
        let host = UIHostingController(rootView: CrewJoinView(model: model, joinsAtOnce: joinsAtOnce)
            .tint(PlowRColor.accent))
        host.presentationController?.delegate = self
        present(host, in: scene)
    }

    private func showUpdateAlert() {
        guard let scene else {
            queue.finished()
            return
        }
        let alert = UIAlertController(title: CrewUpdateCopy.title, message: CrewUpdateCopy.text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: CrewUpdateCopy.notNow, style: .cancel) { [weak self] _ in
            self?.finish()
        })
        alert.addAction(UIAlertAction(title: CrewUpdateCopy.openAppStore, style: .default) { [weak self] _ in
            if let url = CrewUpdateCopy.appStoreURL { UIApplication.shared.open(url) }
            self?.finish()
        })
        present(alert, in: scene)
    }

    private func present(_ controller: UIViewController, in scene: UIWindowScene) {
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        self.window = window
        window.rootViewController?.present(controller, animated: true)
    }

    /// The join screen closes (its model already dealt with the invite).
    func close() {
        guard let window, !closing else { return }
        closing = true
        if let presented = window.rootViewController?.presentedViewController {
            presented.dismiss(animated: true) { [weak self] in self?.finish() }
        } else {
            finish()
        }
    }

    /// The window goes; the app's own takes taps back.
    private func finish() {
        guard let window else { return }
        window.isHidden = true
        window.windowScene?.windows.first { $0 !== window && $0.windowLevel == .normal }?.makeKey()
        self.window = nil
        model = nil
        closing = false
        queue.finished()
    }

    /// Swiped down: Not Now.
    nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        Task { @MainActor in
            if let model = self.model, model.step != .closed {
                model.dismiss()
            } else {
                self.finish()
            }
        }
    }

    /// No swipe away while joining: the answer is on its way.
    nonisolated func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        MainActor.assumeIsolated { model?.step != .joining }
    }
}

/// What the join window owes and shows, apart from UIKit: the update alert
/// is shown once however often it is asked for while owed or up, and a join
/// screen gives way to a different invite tapped since (unless a Join is
/// under way, whose answer is for the invite it shows).
struct CrewWindowQueue: Equatable {
    enum Showing: Equatable {
        case none
        case updateAlert
        case join(CrewInvite)
    }

    enum Next: Equatable {
        case nothing
        case showUpdateAlert
        case showJoin(CrewInvite)
        /// The join screen shows another invite than the one waiting: close it.
        case replace
    }

    private(set) var updateOwed = false
    private(set) var showing = Showing.none

    /// An invite arrived with crew sharing off.
    mutating func askToUpdate() {
        if showing != .updateAlert { updateOwed = true }
    }

    mutating func next(waiting: CrewInvite?, joining: Bool) -> Next {
        switch showing {
        case .none:
            if updateOwed {
                updateOwed = false
                showing = .updateAlert
                return .showUpdateAlert
            }
            guard let waiting else { return .nothing }
            showing = .join(waiting)
            return .showJoin(waiting)
        case .updateAlert:
            return .nothing
        case .join(let shown):
            guard let waiting, waiting != shown, !joining else { return .nothing }
            return .replace
        }
    }

    /// The window closed.
    mutating func finished() { showing = .none }
}

/// The join screen, and what Join came to.
struct CrewJoinView: View {
    let model: CrewJoinModel
    /// Debug sample states only: Join is tapped at once, to show its answer.
    var joinsAtOnce = false

    var body: some View {
        NavigationStack {
            Group {
                switch model.step {
                case .checking, .closed:
                    waiting(CrewJoinCopy.checking)
                case .joining:
                    waiting(CrewJoinCopy.joining)
                case .asking:
                    asking
                case .message(let message):
                    messageView(message)
                }
            }
            .background(PlowRColor.ground)
        }
        .task {
            await model.begin()
            if joinsAtOnce, model.step == .asking, let choice = model.choices.first { await model.join(choice) }
        }
    }

    private func waiting(_ text: String) -> some View {
        VStack(spacing: PlowRLayout.space3) {
            ProgressView()
            Text(text).foregroundStyle(PlowRColor.inkSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var asking: some View {
        // Scrolls when the text is taller than the screen (larger text
        // sizes); at the default size it all fits above the buttons.
        ScrollView {
            VStack(alignment: .leading, spacing: PlowRLayout.space3) {
                Text(CrewJoinCopy.title(company: model.company))
                    .font(PlowRFont.title)
                    .foregroundStyle(PlowRColor.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(CrewJoinCopy.intro(company: model.company))
                    .foregroundStyle(PlowRColor.ink)
                block("You'll see", [CrewJoinCopy.youllSee])
                block("You won't see", [CrewJoinCopy.youWontSee])
                block("Good to know", CrewJoinCopy.goodToKnow(company: model.company))
                if model.businessSignedIn {
                    Text(CrewJoinCopy.ownBusiness(company: model.company))
                        .foregroundStyle(PlowRColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(PlowRLayout.space3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PlowRColor.surface, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(.horizontal, PlowRLayout.space4)
            .padding(.vertical, PlowRLayout.space3)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: PlowRLayout.space2) {
                ForEach(Array(model.choices.enumerated()), id: \.offset) { index, choice in
                    if index == 0 {
                        Button(CrewJoinCopy.button(choice)) { Task { await model.join(choice) } }
                            .buttonStyle(.plowRAction)
                    } else {
                        Button(CrewJoinCopy.button(choice)) { Task { await model.join(choice) } }
                            .buttonStyle(.plowRSecondary)
                    }
                }
                notNow
            }
            .padding(.horizontal, PlowRLayout.space4)
            .padding(.vertical, PlowRLayout.space3)
            .background(PlowRColor.ground)
        }
    }

    /// Not Now: plain text at the minimum tap height, the whole row tappable.
    private var notNow: some View {
        Button { model.dismiss() } label: {
            Text("Not Now").frame(maxWidth: .infinity, minHeight: PlowRLayout.minTapTarget)
                .contentShape(Rectangle())
        }
    }

    private func block(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
            Text(title).font(.headline).foregroundStyle(PlowRColor.ink)
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: PlowRLayout.space2) {
                    Text(verbatim: "•").foregroundStyle(PlowRColor.inkSecondary)
                    Text(line).foregroundStyle(PlowRColor.ink)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func messageView(_ message: CrewJoinMessage) -> some View {
        ContentUnavailableView {
            Text(CrewJoinCopy.title(message, company: model.company))
                .font(.title3.weight(.semibold))
                .foregroundStyle(PlowRColor.ink)
        } description: {
            if let text = CrewJoinCopy.text(message, company: model.company) { Text(text) }
        } actions: {
            VStack(spacing: PlowRLayout.space2) {
                if message.offersJoin {
                    Button("Join") { Task { await model.joinAgain() } }.buttonStyle(.plowRAction)
                    notNow
                } else if case .crewEnded = message {
                    Button("OK") { model.acknowledgeEnding() }.buttonStyle(.plowRAction)
                } else {
                    Button("OK") { model.dismiss() }.buttonStyle(.plowRAction)
                }
            }
            .padding(.horizontal, PlowRLayout.space4)
        }
    }
}
