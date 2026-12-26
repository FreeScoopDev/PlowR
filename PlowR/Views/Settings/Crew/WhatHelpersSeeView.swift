import SwiftUI

/// What helpers see, and never see: shown before every invite (with
/// Continue, the owner's act that starts sharing) and from the Crew screen
/// (without). The note names are the ones the stop's page shows, so they
/// match what the owner typed into.
struct WhatHelpersSeeView: View {
    /// Continue's action; nil when the screen is only being read.
    var onContinue: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    static let sees = [
        "The routes you share, and their stops.",
        "Client names, addresses, and phone numbers on those routes.",
        "Everything typed into a stop's notes: Stop Notes, the place's Route Notes (gate codes, where to start), and Equipment notes. If you typed a price or anything private into a note, helpers see that too.",
        "Service names on the checklist."
    ]

    static let neverSees = [
        "Prices, invoices, payments, quotes, or contracts.",
        "Reports with money.",
        "Clients who are not on a shared route."
    ]

    static let goodToKnow = [
        "Update PlowR on all your devices before you share.",
        "Invite only people you trust with your clients' details.",
        "Removing a helper takes your routes off their phone the next time it connects to the internet. A phone that stays offline keeps its copy until then.",
        "Photos helpers take use your iCloud storage."
    ]

    var body: some View {
        List {
            Section(title: "Helpers See") {
                lines(Self.sees, symbol: "eye", tint: PlowRColor.brand)
            }
            .listRowBackground(PlowRColor.surface)
            Section(title: "Helpers Never See") {
                lines(Self.neverSees, symbol: "eye.slash", tint: PlowRColor.inkSecondary)
            }
            .listRowBackground(PlowRColor.surface)
            Section(title: "Good to Know") {
                lines(Self.goodToKnow, symbol: "info.circle", tint: PlowRColor.inkSecondary)
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle("What Helpers See")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if onContinue != nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let onContinue {
                Button {
                    onContinue()
                    dismiss()
                } label: {
                    Text("Continue").frame(maxWidth: .infinity)
                }
                .buttonStyle(.plowRAction)
                .padding(.horizontal)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
            }
        }
    }

    private func lines(_ lines: [String], symbol: String, tint: Color) -> some View {
        ForEach(lines, id: \.self) { line in
            Label {
                Text(line).foregroundStyle(PlowRColor.ink)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint)
            }
        }
    }
}
