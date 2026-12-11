import Foundation

/// The route's date: the day a run's work counts for. A run belongs to the
/// day it started, which is right for a route that starts in the evening and
/// runs past midnight. A driver who sets off at 12:20 AM for the evening's
/// visits is already on the next day, so the route screen offers the day
/// before (Joe, 2026-12-10: let the user set it). Never changed by itself.
nonisolated enum RouteDate {
    enum Choice {
        /// The day the run started.
        case startDay
        case dayBefore
    }

    /// Whether a run that started then shows its date: between midnight and
    /// noon. One started later already counts for that evening.
    static func isOffered(runStartedAt: Date, calendar: Calendar = .current) -> Bool {
        calendar.component(.hour, from: runStartedAt) < 12
    }

    /// The date of `choice`. The day before is given as its noon, so it's
    /// still that day on a device a few time zones away.
    static func day(_ choice: Choice, runStartedAt: Date, calendar: Calendar = .current) -> Date {
        switch choice {
        case .startDay: return runStartedAt
        case .dayBefore:
            let start = calendar.startOfDay(for: runStartedAt)
            // By the calendar, not 24 hours: a daylight-saving day is 23 or 25.
            guard let before = calendar.date(byAdding: .day, value: -1, to: start) else { return runStartedAt }
            return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: before) ?? before
        }
    }

    /// "Fri, Dec 11".
    static func short(_ day: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        day.formatted(style(calendar, locale).weekday(.abbreviated).month(.abbreviated).day())
    }

    /// "Friday, December 11", for VoiceOver.
    static func spoken(_ day: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        day.formatted(style(calendar, locale).weekday(.wide).month(.wide).day())
    }

    private static func style(_ calendar: Calendar, _ locale: Locale) -> Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }
}
