import WidgetKit
import SwiftUI

// MARK: - Data (TodayRouteWidgetData, shared with the app: WidgetDataStore.swift)

extension TodayRouteWidgetData {
    /// What the app last wrote, or an empty route.
    static func current() -> TodayRouteWidgetData { WidgetDataStore.read() ?? TodayRouteWidgetData() }

    static let placeholder = TodayRouteWidgetData(
        routeName: "Monday Route",
        totalStops: 8, completedStops: 3,
        nextStopName: "Johnson Residence",
        nextStopAddress: "42 Oak Street",
        isActive: true,
        lastUpdated: Date()
    )

    /// Every stop done, the route not ended yet.
    static let allDone = TodayRouteWidgetData(routeName: "Monday Route", totalStops: 8, completedStops: 8, isActive: true)
    /// Ended.
    static let ended = TodayRouteWidgetData(routeName: "Monday Route", totalStops: 8, completedStops: 8, isActive: false)
    /// Ended with stops left.
    static let endedEarly = TodayRouteWidgetData(routeName: "Monday Route", totalStops: 10, completedStops: 3,
                                                 isActive: false)
}

// MARK: - Timeline Entry

struct RouteEntry: TimelineEntry {
    let date: Date
    let data: TodayRouteWidgetData
}

// MARK: - Provider

struct PlowRWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> RouteEntry {
        RouteEntry(date: Date(), data: .placeholder)
    }
    func getSnapshot(in context: Context, completion: @escaping (RouteEntry) -> Void) {
        completion(RouteEntry(date: Date(), data: .current()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<RouteEntry>) -> Void) {
        let entry = RouteEntry(date: Date(), data: .current())
        let refresh = Date().addingTimeInterval(5 * 60)
        completion(Timeline(entries: [entry], policy: .after(refresh)))
    }
}

// MARK: - Widget Views

struct PlowRWidgetEntryView: View {
    var entry: RouteEntry
    @Environment(\.widgetFamily) var family

    var body: some View {
        Group {
            switch family {
            case .systemMedium: mediumView
            default:            smallView
            }
        }
        .widgetURL(PlowRLink.activeRoute.url)
    }

    // MARK: Small

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 5) {
                Image(systemName: "truck.box.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PlowRColor.brand)
                Text("PlowR")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if entry.data.isActive {
                Spacer()
                Text(entry.data.routeName)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(entry.data.stopLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                ProgressView(value: entry.data.progress)
                    .tint(PlowRColor.Status.done.fill)
                    .padding(.vertical, 5)
                // A client's name and address are hidden while the phone is
                // locked (StandBy, an iPad's Lock Screen); the counts aren't.
                if !entry.data.nextStopName.isEmpty {
                    Text(entry.data.nextStopName)
                        .privacySensitive()
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
            } else if entry.data.isComplete {
                Spacer()
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(PlowRColor.Status.done.fill)
                Text("Route Complete")
                    .font(.subheadline.bold())
                    .padding(.top, 4)
                Text("\(entry.data.completedStops) stops done")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else if entry.data.isEndedEarly {
                // Ended with stops left: never "Route Complete".
                Spacer()
                Image(systemName: "flag.checkered")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text(TodayRouteWidgetData.endedLine(completed: entry.data.completedStops,
                                                    total: entry.data.totalStops))
                    .font(.subheadline.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(.top, 4)
                Spacer()
            } else {
                Spacer()
                Image(systemName: "map")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("No Active\nRoute")
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .padding(.top, 4)
                Spacer()
            }
        }
        .padding(12)
    }

    // MARK: Medium

    private var mediumView: some View {
        HStack(spacing: 14) {
            if entry.data.isActive {
                // Left column — icon + numeric progress
                VStack(spacing: 6) {
                    Image(systemName: "truck.box.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(PlowRColor.brand)
                    Text("\(entry.data.completedStops)/\(entry.data.totalStops)")
                        .font(.title3.bold())
                        .foregroundStyle(PlowRColor.brand)
                    Text("stops")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(width: 64)

                Divider()

                // Right column — route name, progress bar, next stop
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(entry.data.routeName)
                            .font(.subheadline.bold())
                            .lineLimit(1)
                        Spacer()
                        // The brand, not done's green: the route is running.
                        Label("Active", systemImage: "circle.fill")
                            .font(.caption2)
                            .foregroundStyle(PlowRColor.brand)
                    }
                    ProgressView(value: entry.data.progress)
                        .tint(PlowRColor.Status.done.fill)
                    if !entry.data.nextStopName.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("NEXT STOP")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(entry.data.nextStopName)
                                .privacySensitive()
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if !entry.data.nextStopAddress.isEmpty {
                                Text(entry.data.nextStopAddress)
                                    .privacySensitive()
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }

            } else if entry.data.isComplete {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(PlowRColor.Status.done.fill)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Route Complete")
                        .font(.headline.bold())
                    Text(entry.data.routeName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("\(entry.data.completedStops) stops completed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()

            } else if entry.data.isEndedEarly {
                // Ended with stops left: never "Route Complete".
                Image(systemName: "flag.checkered")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(TodayRouteWidgetData.endedLine(completed: entry.data.completedStops,
                                                        total: entry.data.totalStops))
                        .font(.headline.bold())
                    Text(entry.data.routeName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()

            } else {
                Image(systemName: "map.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("PlowR")
                        .font(.headline.bold())
                    Text("No active route")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Open the app to start a route")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }
        }
        .padding(14)
    }
}

// MARK: - Widget Definition

struct PlowRTodayRouteWidget: Widget {
    let kind: String = WidgetDataStore.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PlowRWidgetProvider()) { entry in
            PlowRWidgetEntryView(entry: entry)
                .containerBackground(PlowRColor.ground, for: .widget)
        }
        .configurationDisplayName("Today's Route")
        .description("See your active route progress and next stop at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Previews

#Preview("Small — Active", as: .systemSmall) {
    PlowRTodayRouteWidget()
} timeline: {
    RouteEntry(date: .now, data: .placeholder)
}

#Preview("Small — Idle", as: .systemSmall) {
    PlowRTodayRouteWidget()
} timeline: {
    RouteEntry(date: .now, data: TodayRouteWidgetData())
}

#Preview("Small — All done", as: .systemSmall) {
    PlowRTodayRouteWidget()
} timeline: {
    RouteEntry(date: .now, data: .allDone)
}

#Preview("Small — Route complete", as: .systemSmall) {
    PlowRTodayRouteWidget()
} timeline: {
    RouteEntry(date: .now, data: .ended)
}

#Preview("Medium — All done", as: .systemMedium) {
    PlowRTodayRouteWidget()
} timeline: {
    RouteEntry(date: .now, data: .allDone)
}

#Preview("Medium — Active", as: .systemMedium) {
    PlowRTodayRouteWidget()
} timeline: {
    RouteEntry(date: .now, data: .placeholder)
}
