import SwiftUI
import AuthenticationServices

struct SignInView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(\.colorScheme) private var colorScheme
    /// Sign in with Apple failed for a reason other than Cancel: say so.
    /// It was ignored, and the button just did nothing.
    @State private var signInFailed = false
    /// On a crew: "Back to <Company>'s Crew", a plain button under the
    /// sign-in (crew sharing, `CrewSettingsCopy.backToCrew`). Nil otherwise.
    var backToCrew: String?
    var onBackToCrew: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            // No Back: there's no role screen before this one any more
            // (Client Mode is hidden), and the Terms line below is the one
            // a new business sees before going on.
            Spacer()

            BrandMark(tagline: "Routes, clients and invoices for\nsnow, lawn and landscaping crews")

            Spacer()

            VStack(spacing: PlowRLayout.space3) {
                SignInWithAppleButton(.signIn) { request in
                    // The name greets the business in Settings. No email: PlowR has no
                    // use for it, so it doesn't ask.
                    request.requestedScopes = [.fullName]
                } onCompletion: { result in
                    switch result {
                    case .success(let auth):
                        if let credential = auth.credential as? ASAuthorizationAppleIDCredential {
                            authManager.signIn(
                                userID: credential.user,
                                fullName: credential.fullName
                            )
                        }
                    case .failure(let error):
                        signInFailed = !SignInFailure.isCancel(error)
                    }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: PlowRLayout.gloveTapTarget)
                .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))

                Text("Your data is kept in your private iCloud, not on our servers.")
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .multilineTextAlignment(.center)

                TermsAgreement()

                if let backToCrew {
                    Button(backToCrew, action: onBackToCrew)
                        .font(.body.weight(.semibold))
                        .frame(minHeight: PlowRLayout.minTapTarget)
                }

                #if DEBUG
                Button("Skip Sign In (Dev Only)") {
                    authManager.signIn(userID: "dev-user", fullName: nil)
                }
                .font(.caption)
                .foregroundStyle(PlowRColor.inkSecondary)
                #endif
            }
            .padding(.horizontal, PlowRLayout.space6 + PlowRLayout.space4)
            .padding(.bottom, PlowRLayout.space6 * 2)
        }
        .frame(maxWidth: .infinity)
        .background(PlowRColor.ground.ignoresSafeArea())
        .alert("Couldn't Sign In", isPresented: $signInFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Apple's sign-in didn't finish. Check you're online and signed in to your Apple Account in the Settings app, then try again.")
        }
    }
}

/// Sign in with Apple's outcomes: Cancel is the user's choice, anything
/// else is a failure to explain.
enum SignInFailure {
    static func isCancel(_ error: Error) -> Bool {
        (error as? ASAuthorizationError)?.code == .canceled
    }
}

#Preview {
    SignInView()
        .environment(AuthManager())
        .preferredColorScheme(.dark)
}
