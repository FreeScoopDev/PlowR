import SwiftUI
import UIKit

/// The line under the weather: when it was fetched ("as of 6:40 PM"), or
/// that the last refresh failed ("Couldn't update · as of …", "Weather
/// unavailable"), which is a button that tries again.
struct WeatherFreshnessLine: View {
    let text: String
    let failed: Bool
    let retry: () -> Void

    /// Nil when there's nothing to say (still loading).
    init?(status: WeatherStatus?, text: String?, retry: @escaping () -> Void) {
        guard let text else { return nil }
        self.text = text
        switch status {
        case .shown(_, _, let failed): self.failed = failed
        case .unavailable: self.failed = true
        default: self.failed = false
        }
        self.retry = retry
    }

    var body: some View {
        if failed {
            Button(action: retry) {
                HStack(spacing: PlowRLayout.space1) {
                    Image(systemName: "arrow.clockwise").accessibilityHidden(true)
                    Text(text)
                }
                .font(.caption)
                .foregroundStyle(PlowRColor.inkSecondary)
                .frame(minHeight: PlowRLayout.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Tries the weather again")
        } else {
            Text(text)
                .font(.caption)
                .foregroundStyle(PlowRColor.inkSecondary)
        }
    }
}

/// Opens Apple's Weather app (`weather` is in LSApplicationQueriesSchemes,
/// without which `canOpenURL` always said no and Home's row did nothing),
/// or the web when it isn't there. Home and the route screen share it.
enum WeatherLink {
    static func destination(canOpenWeatherApp: Bool) -> URL? {
        canOpenWeatherApp ? URL(string: "weather://") : URL(string: "https://weather.com")
    }

    static func open() {
        let app = URL(string: "weather://").map { UIApplication.shared.canOpenURL($0) } ?? false
        if let url = destination(canOpenWeatherApp: app) { UIApplication.shared.open(url) }
    }
}
