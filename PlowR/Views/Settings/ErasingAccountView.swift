import SwiftUI

/// In place of the tabs while Delete Everything runs, and after it ends
/// with something left (AccountErase). Reads no record: everything it says
/// comes from AccountErase. What Settings said during the erase is said
/// here, in the same words.
struct ErasingAccountView: View {
    @Bindable var erase: AccountErase

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PlowRColor.ground.ignoresSafeArea())
            .onAppear { erase.coverShown() }
            .alert("iCloud Hasn't Confirmed Yet", isPresented: Binding(
                get: { erase.phase == .unconfirmed }, set: { if !$0 { erase.acknowledgeUnconfirmed() } }
            )) {
                Button("OK") { erase.acknowledgeUnconfirmed() }
            } message: {
                Text(ICloudDeleteWait.unconfirmedMessage)
            }
            .alert("Your iCloud Data Isn't Here Yet", isPresented: Binding(
                get: { erase.phase == .notArrived }, set: { if !$0 { erase.acknowledgeNotArrived() } }
            )) {
                Button("OK") { erase.acknowledgeNotArrived() }
            } message: {
                Text(ICloudDeleteWait.notArrivedMessage)
            }
    }

    @ViewBuilder private var content: some View {
        switch erase.phase {
        case .removingFromICloud:
            RemovingFromICloudView()
        case .failed(let failures):
            failed(failures)
        default:
            VStack(spacing: PlowRLayout.space4) {
                ProgressView()
                Text(ErasingCopy.deleting)
                    .font(.headline)
                    .foregroundStyle(PlowRColor.ink)
            }
            .padding(PlowRLayout.space6)
        }
    }

    private func failed(_ failures: [AccountEraser.Failure]) -> some View {
        // Scrolls: at the largest text sizes it's taller than the screen.
        ScrollView {
            VStack(spacing: PlowRLayout.space4) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(PlowRColor.Status.overdue.text)
                Text(DeleteDataCopy.left(failures))
                    .font(.subheadline)
                    .foregroundStyle(PlowRColor.ink)
                    .multilineTextAlignment(.center)
                // Only the user can fix this one, so say how.
                if let calendar = failures.first(where: { $0.step == AccountEraser.calendarStep }) {
                    Text(calendar.reason)
                        .font(.subheadline)
                        .foregroundStyle(PlowRColor.inkSecondary)
                        .multilineTextAlignment(.center)
                }
                Button(ErasingCopy.tryAgain) { erase.retry() }
                    .buttonStyle(.plowRAction)
                Text(ErasingCopy.reopen)
                    .font(.footnote)
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(PlowRLayout.space6)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
    }
}

/// What ErasingAccountView says, apart from the screen for a test.
enum ErasingCopy {
    static let deleting = "Deleting your data…"
    static let tryAgain = "Try Again"
    static let reopen = "To go back to PlowR without trying again, close it and open it again."
}
