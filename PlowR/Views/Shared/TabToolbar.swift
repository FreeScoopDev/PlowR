import SwiftUI

extension View {
    /// Search and Settings in a tab root's toolbar, the same on all five
    /// tabs: Search pushes the one search across clients, documents, routes
    /// and jobs; Settings opens as a sheet. Each tab keeps its own + and Help.
    /// Apply it inside the tab's NavigationStack, so Search can push.
    /// `onSettingsClosed` runs when the Settings sheet closes (Home re-reads
    /// its Get Started flag, which Show Get Started clears).
    func tabToolbar(onSettingsClosed: @escaping () -> Void = {}) -> some View {
        modifier(TabToolbar(onSettingsClosed: onSettingsClosed))
    }
}

/// `tabToolbar()`. The sheet is presented from the tab, inside MainTabView,
/// so Settings gets the same environment from every tab: the model context,
/// the signed-in user, the route store, PlowR Pro's access
/// (`.providesAccess()`), as Home's did.
private struct TabToolbar: ViewModifier {
    var onSettingsClosed: () -> Void
    @State private var showingSettings = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { GlobalSearchView() } label: {
                        Image(systemName: PlowRSymbol.search.name)
                    }
                    .accessibilityLabel("Search")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: {
                        Image(systemName: PlowRSymbol.settings.name)
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showingSettings, onDismiss: onSettingsClosed) {
                NavigationStack { SettingsView() }
            }
    }
}
