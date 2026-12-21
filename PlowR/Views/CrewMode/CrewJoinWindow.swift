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
    /// Observed: when it closes, an invite that came in meanwhile opens.
    private(set) var isShowing = false
    /// An invite arrived with crew sharing off: the update alert is owed.
    private(set) var updateOwed = false

    /// The scene an invite arrived in.
    func prefer(_ scene: UIWindowScene?) {
        if let scene { preferredScene = scene }
    }

    /// With crew sharing off: the alert is owed, and shown when it can be.
    func askToUpdate(in scene: UIWindowScene?) {
        prefer(scene)
        updateOwed = true
    }

    /// Shows what is owed, if anything and nothing else is up: the update
    /// alert, or the join screen for the invite waiting for Join.
    func showIfDue(sync: CrewHelperSync, businessSignedIn: Bool, businessRouteRunning: @escaping () -> Bool,
                   setRole: @escaping (String) -> Void) {
        guard window == nil else { return }
        if updateOwed {
            showUpdateAlert()
        } else if let invite = sync.invite {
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
        guard let scene else { return }
        model.onClose = { [weak self] in self?.close() }
        self.model = model
        let host = UIHostingController(rootView: CrewJoinView(model: model, joinsAtOnce: joinsAtOnce)
            .tint(PlowRColor.accent))
        host.presentationController?.delegate = self
        present(host, in: scene)
    }

    private func showUpdateAlert() {
        guard let scene else { return }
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
        isShowing = true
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
        updateOwed = false
        isShowing = false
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
        ScrollView {
            VStack(alignment: .leading, spacing: PlowRLayout.space4) {
                Text(CrewJoinCopy.title(company: model.company))
                    .font(PlowRFont.screenTitle)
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
                        .padding(PlowRLayout.space3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PlowRColor.surface, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(PlowRLayout.space4)
        }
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
                Button("Not Now") { model.dismiss() }
                    .frame(minHeight: PlowRLayout.minTapTarget)
            }
            .padding(PlowRLayout.space4)
            .background(PlowRColor.ground)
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
            if message.offersJoin {
                Button("Join") { Task { await model.joinAgain() } }.plowRProminent()
                Button("Not Now") { model.dismiss() }
            } else {
                Button("OK") { model.dismiss() }.plowRProminent()
            }
        }
    }
}
