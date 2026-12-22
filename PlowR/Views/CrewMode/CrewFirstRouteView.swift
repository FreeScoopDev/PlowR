import SwiftUI

/// Once, before a helper's first route: what the business sees of it.
/// Continue goes on to iOS's own question about location.
struct CrewFirstRouteView: View {
    let company: String?
    let onContinue: () -> Void
    @Environment(\.dismiss) private var dismiss

    private static let symbols = [PlowRSymbol.workLog.name, "location", "checkmark.icloud"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PlowRLayout.space6) {
                Text(CrewRunCopy.firstTitle).font(PlowRFont.title).foregroundStyle(PlowRColor.ink)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(zip(Self.symbols, CrewRunCopy.firstPoints(company: company))), id: \.0) { symbol, text in
                    Label { Text(text).foregroundStyle(PlowRColor.ink) } icon: {
                        Image(systemName: symbol).foregroundStyle(PlowRColor.brand)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(PlowRLayout.space6)
        }
        .background(PlowRColor.ground)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: PlowRLayout.space2) {
                Button {
                    dismiss()
                    onContinue()
                } label: {
                    Text(CrewRunCopy.firstContinue)
                }
                .buttonStyle(.plowRAction)
                Button(CrewRunCopy.notNow) { dismiss() }.buttonStyle(.plowRSecondary)
            }
            .padding(.horizontal, PlowRLayout.space4)
            .padding(.vertical, PlowRLayout.space3)
            .background(PlowRColor.ground)
        }
    }
}
