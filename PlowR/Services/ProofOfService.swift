import Foundation
import SwiftData
import UIKit

/// The Service Report: the work done at one of a client's places over a
/// period, visit by visit, with what PlowR recorded about each, the
/// services, notes and photos. What a contractor hands an insurer or a
/// lawyer after a slip-and-fall claim, or a client who disputes a bill.
/// Read from the Service Log (ServiceRecord) and the job photos (StopPhoto).
///
/// Every statement in it is only what PlowR actually recorded, said for
/// what it is, because a document for a claim is worthless the moment one
/// line of it is shown to overstate:
/// - A visit's times are printed only for a route stop, which PlowR timed:
///   "started" is when the stop became the current one (the route started,
///   or the stop before it was completed), so it includes the travel there;
///   "completed" is when it was marked done. The minutes run from GPS's
///   arrival when PlowR caught it, and say so; otherwise from "started". A visit completed from the
///   Schedule, or logged by hand, has no time PlowR recorded, and says so.
/// - Each visit says where its record came from (route, Schedule, by hand),
///   and that times can be edited in PlowR.
/// - A photo shows when it was taken only when PlowR knows it (taken with
///   its camera, or a library photo's EXIF time), and its date when that
///   isn't the visit's day. Older photos were stamped when they were saved,
///   not taken, so they show no time.
/// - The address is the one the work was recorded at, not today's.
enum ProofOfService {
    static let title = "SERVICE REPORT"

    /// A period to report on.
    struct Period: Hashable, Identifiable {
        /// Which choice it is, never when: most periods end now, so their
        /// dates are new at every read, and a choice kept by its dates was
        /// never found again (another period was reported instead).
        enum Choice: Hashable {
            case contract(UUID)
            case last30Days
            case thisYear
            case chosenDates
        }

        let id: Choice
        var label: String
        var start: Date
        var end: Date

        /// The period by its days, as the PDF prints it: the same from one
        /// moment to the next, and different once its dates or name are (past
        /// midnight, or its contract edited on another device). A PDF is
        /// offered only while this is what it was made for.
        func byDay(calendar: Calendar = .current) -> Period {
            Period(id: id, label: label, start: calendar.startOfDay(for: start), end: calendar.startOfDay(for: end))
        }
    }

    /// The periods offered for a place: each signed contract covering it
    /// that has begun (its season so far, to the day it ended or was
    /// cancelled), the last 30 days, and this year.
    static func periods(for client: Client, placeID: String, now: Date = .now,
                        calendar: Calendar = .current) -> [Period] {
        let contracts = (client.contracts ?? [])
            .filter { $0.signedAt != nil && $0.placeIDs.contains(placeID) && $0.startDate <= now }
            .sorted { $0.startDate > $1.startDate }
            .map { contract in
                Period(id: .contract(contract.id), label: contract.name, start: contract.startDate,
                       end: min(contract.endDate, contract.cancelledAt ?? contract.endDate, now))
            }
        let today = calendar.startOfDay(for: now)
        let thirty = Period(id: .last30Days, label: "Last 30 Days",
                            start: calendar.date(byAdding: .day, value: -29, to: today) ?? today, end: now)
        let year = Period(id: .thisYear, label: "This Year",
                          start: calendar.dateInterval(of: .year, for: now)?.start ?? today, end: now)
        return contracts + [thirty, year]
    }

    /// The period to report on, with its dates as of `now`: the one chosen,
    /// or the first offered when none is yet or the chosen one is gone (its
    /// contract deleted on another device). `from` and `to` are Chosen Dates'.
    static func period(_ choice: Period.Choice?, for client: Client, placeID: String, from start: Date, to end: Date,
                       now: Date = .now, calendar: Calendar = .current) -> Period {
        if choice == .chosenDates {
            return Period(id: .chosenDates, label: "Chosen Dates", start: start, end: max(start, end))
        }
        let offered = periods(for: client, placeID: placeID, now: now, calendar: calendar)
        return offered.first { $0.id == choice } ?? offered.first
            ?? Period(id: .thisYear, label: "This Year", start: now, end: now)
    }

    /// A place work can be reported on: one of the client's (active or not),
    /// or one only their records name now (removed since), with the address
    /// the work was recorded at.
    struct ReportPlace: Identifiable, Equatable {
        let id: String
        let label: String
        let address: String
        /// Its pin, for the weather; none for a place only records name.
        var latitude: Double = 0
        var longitude: Double = 0
    }

    /// The client's places, then any their records name that isn't one any
    /// more: a property made inactive or removed after the season is the one
    /// a claim is most likely about.
    static func places(of client: Client, in context: ModelContext) -> [ReportPlace] {
        var places = Place.all(of: client).map {
            ReportPlace(id: $0.id, label: $0.isMain ? "Main Address" : $0.label, address: $0.address,
                        latitude: $0.latitude, longitude: $0.longitude)
        }
        for property in Place.ordered(client.properties ?? []) where !places.contains(where: { $0.id == property.id.uuidString }) {
            let place = Place.of(property)
            places.append(ReportPlace(id: place.id, label: "\(place.label) (inactive)", address: place.address,
                                      latitude: place.latitude, longitude: place.longitude))
        }
        let records = ServiceLog.records(ofClient: client.id.uuidString, in: context)
        for record in records {
            let id = Place.id(of: client, propertyID: record.propertyID)
            guard !places.contains(where: { $0.id == id }) else { continue }
            places.append(ReportPlace(id: id, label: "\(record.propertyAddress.isEmpty ? "Former property" : record.propertyAddress) (removed)",
                                      address: record.propertyAddress))
        }
        return places
    }

    /// One visit: a job in the Service Log and its photos.
    struct Visit: Identifiable {
        let record: ServiceRecord
        let photos: [StopPhoto]
        var id: UUID { record.id }
    }

    /// A day marked below the contract's snow trigger (TriggerCheck), and
    /// its photos.
    struct Check: Identifiable {
        let check: TriggerCheck
        let photos: [StopPhoto]
        var id: UUID { check.id }
    }

    /// The days at `placeID` marked below the contract's trigger in
    /// `start…end`, oldest first, one per day: a check at the stop over a
    /// mark by hand (it's PlowR's record of being there), then the earliest.
    /// Photos in `hiding` (a delete held back for its Undo, UndoCenter) are left out.
    static func checks(of client: Client, placeID: String, from start: Date, to end: Date,
                       hiding pending: Set<PersistentIdentifier> = [],
                       in context: ModelContext, calendar: Calendar = .current) -> [Check] {
        let first = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        let inPeriod = TriggerChecks.of(clientID: client.id.uuidString, in: context).filter {
            let day = calendar.startOfDay(for: $0.day)
            return $0.placeID == placeID && day >= first && day <= last
        }
        return Dictionary(grouping: inPeriod) { calendar.startOfDay(for: $0.day) }
            .values.compactMap { sameDay in
                sameDay.min { ($0.isFromStop ? 0 : 1, $0.checkedAt) < ($1.isFromStop ? 0 : 1, $1.checkedAt) }
            }
            .sorted { $0.day < $1.day }
            .map { check in
                Check(check: check, photos: TriggerChecks.photos(of: check, in: context)
                    .filter { !pending.contains($0.persistentModelID) })
            }
    }

    /// What the report says about a day below the trigger, line by line.
    static func lines(of check: Check, timeZone: TimeZone = .current, locale: Locale = .current) -> [String] {
        let check = check.check
        var time = Date.FormatStyle.dateTime.hour().minute().locale(locale)
        time.timeZone = timeZone
        var lines: [String]
        if check.isFromStop {
            lines = ["Checked on a route at \(check.checkedAt.formatted(time)): below the contract's snow trigger, "
                     + "not cleared"]
            lines.append(check.arrivedAt.map { "Arrived \($0.formatted(time)) (\(gpsNote))" }
                         ?? "\(arrivalNotCaught) (GPS)")
            if !check.routeName.isEmpty { lines.append("Route: \(check.routeName)") }
        } else {
            var when = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute().locale(locale)
            when.timeZone = timeZone
            lines = ["Marked below the contract's snow trigger by hand (\(check.checkedAt.formatted(when))); "
                     + "not a check at the property recorded by PlowR"]
        }
        if !check.note.isEmpty { lines.append("Notes: \(check.note)") }
        return lines
    }

    /// The jobs at `placeID` (Place.id) whose day (the day each started)
    /// falls in `start…end`, whole days, oldest first, with their photos.
    /// The same job recorded on two devices before iCloud merged them is
    /// listed once (the oldest copy, as the merge keeps). Photos in `hiding`
    /// (a delete held back for its Undo, UndoCenter) are left out.
    static func visits(of client: Client, placeID: String, from start: Date, to end: Date,
                       hiding pending: Set<PersistentIdentifier> = [],
                       in context: ModelContext, calendar: Calendar = .current) -> [Visit] {
        let first = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        let inPeriod = ServiceLog.records(ofClient: client.id.uuidString, in: context).filter { record in
            let day = calendar.startOfDay(for: record.startedAt ?? record.performedAt)
            return Place.id(of: client, propertyID: record.propertyID) == placeID && day >= first && day <= last
        }
        let records = Dictionary(grouping: inPeriod) { $0.sourceKey.isEmpty ? $0.id.uuidString : $0.sourceKey }
            .values.compactMap { ServiceLog.oldest($0) }
            .sorted { ($0.startedAt ?? $0.performedAt) < ($1.startedAt ?? $1.performedAt) }
        let clientID = client.id.uuidString
        let photos = (try? context.fetch(FetchDescriptor<StopPhoto>(predicate: #Predicate { $0.clientID == clientID }))) ?? []
        let shown = photos.filter { !$0.recordID.isEmpty && !pending.contains($0.persistentModelID) }
        let byRecord = Dictionary(grouping: shown, by: \.recordID)
        return records.map { record in
            Visit(record: record, photos: StopPhoto.ordered(byRecord[record.id.uuidString] ?? []))
        }
    }

    /// Where a visit's record came from, as the report says it.
    static func source(of record: ServiceRecord) -> String {
        switch record.source {
        case .route: "Tracked on a route"
        case .visit: "Completed from the Schedule"
        case .manual: "Logged by hand"
        case .beforeLog: "Completed from the Schedule (before PlowR kept jobs)"
        }
    }

    /// A visit's times, only where PlowR recorded them: a route stop's
    /// start (including the travel there) and completion, and minutes said
    /// for the basis they were counted on (StopMinutes). In the phone's own
    /// clock style.
    static func times(of record: ServiceRecord, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        guard record.source == .route, let started = record.startedAt else { return "Time not recorded by PlowR" }
        var time = Date.FormatStyle.dateTime.hour().minute().locale(locale)
        time.timeZone = timeZone
        var text = "Started \(started.formatted(time)) · Completed \(record.performedAt.formatted(time))"
        if record.minutes >= 1 {
            let count = Int(record.minutes.rounded())
            text += ServiceLog.minutesBasis(of: record) == .fromArrival
                ? " · \(count) min, GPS arrival to completion"
                : " · \(count) min, including travel"
        }
        return text
    }

    /// What GPS's times are said with, wherever they show.
    static var gpsNote: String { gpsNote(radius: SiteMonitor.radius) }
    static func gpsNote(radius: Double) -> String { "GPS, within \(about(radius))" }
    /// Under the job page's GPS rows.
    static var siteFooter: String { siteFooter(radius: SiteMonitor.radius) }
    static func siteFooter(radius: Double) -> String {
        "When the phone came into and went out of an area \(about(radius)) around the pin, as iOS reported it. "
            + "Kept as recorded: they can't be edited."
    }

    /// The job-site area's size as PlowR says it, from its radius in metres.
    static func about(_ radius: Double) -> String { "about \(Int(radius.rounded())) m" }
    static let arrivalNotCaught = "Arrival not caught"
    static let departureNotCaught = "Departure not caught"

    /// A route stop's arrival and departure as GPS saw them, if it saw
    /// either; nil if it saw neither. With the time on site when it saw both.
    static func siteTimes(of record: ServiceRecord, timeZone: TimeZone = .current,
                          locale: Locale = .current) -> String? {
        guard record.arrivedAt != nil || record.leftAt != nil else { return nil }
        var time = Date.FormatStyle.dateTime.hour().minute().locale(locale)
        time.timeZone = timeZone
        let arrived = record.arrivedAt.map { "Arrived \($0.formatted(time))" } ?? arrivalNotCaught
        let left = record.leftAt.map { "Left \($0.formatted(time))" } ?? departureNotCaught
        let onSite = timeOnSite(of: record).map { " · \(onSiteText($0))" } ?? ""
        return "\(arrived) · \(left)\(onSite) (\(gpsNote))"
    }

    /// How long the phone was in the stop's area: from GPS's arrival to its
    /// departure. Only when GPS caught both, and in that order; nil
    /// otherwise, never a guess (SiteTimes keeps only what was seen).
    static func timeOnSite(arrivedAt: Date?, leftAt: Date?) -> TimeInterval? {
        guard let arrivedAt, let leftAt, leftAt >= arrivedAt else { return nil }
        return leftAt.timeIntervalSince(arrivedAt)
    }

    static func timeOnSite(of record: ServiceRecord) -> TimeInterval? {
        timeOnSite(arrivedAt: record.arrivedAt, leftAt: record.leftAt)
    }

    /// A time on site, to the nearest minute: "38 min on site",
    /// "1 h 05 min on site", "under 1 min on site".
    static func onSiteText(_ interval: TimeInterval) -> String {
        "\(duration(interval)) on site"
    }

    /// A row on the job's page: "Arrived", "7:02 AM".
    struct SiteRow: Hashable {
        var label: String
        var value: String
    }

    /// The job's page's GPS rows: Arrived and Left ("Not caught" where GPS
    /// missed one) and, when it caught both, On Site (GPS). None when it
    /// caught neither. Shown as recorded: these can't be edited. A time on
    /// another day than the job's (its Done date moved) gives its date, so
    /// it can't pass as that day's.
    static func siteRows(of record: ServiceRecord, timeZone: TimeZone = .current,
                         locale: Locale = .current) -> [SiteRow] {
        guard record.arrivedAt != nil || record.leftAt != nil else { return [] }
        var time = Date.FormatStyle.dateTime.hour().minute().locale(locale)
        time.timeZone = timeZone
        var day = Date.FormatStyle.dateTime.month(.abbreviated).day().year().locale(locale)
        day.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let jobDay = record.performedAt
        func when(_ date: Date?) -> String {
            guard let date else { return "Not caught" }
            return calendar.isDate(date, inSameDayAs: jobDay) ? date.formatted(time)
                : "\(date.formatted(day)) \(date.formatted(time))"
        }
        var rows = [SiteRow(label: "Arrived", value: when(record.arrivedAt)),
                    SiteRow(label: "Left", value: when(record.leftAt))]
        if let onSite = timeOnSite(of: record) { rows.append(SiteRow(label: "On Site (GPS)", value: duration(onSite))) }
        return rows
    }

    /// The time on site where a list shows it: "26 min on site (GPS)".
    static func onSiteListText(_ interval: TimeInterval) -> String { "\(onSiteText(interval)) (GPS)" }

    /// "38 min", "1 h 05 min", "under 1 min".
    static func duration(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded())
        guard minutes >= 1 else { return "under 1 min" }
        guard minutes >= 60 else { return "\(minutes) min" }
        return "\(minutes / 60) h \(String(format: "%02d", minutes % 60)) min"
    }

    /// What the report says about a visit, line by line (also what tests read).
    static func lines(of visit: Visit, placeAddress: String, timeZone: TimeZone = .current,
                      locale: Locale = .current) -> [String] {
        let record = visit.record
        var lines = [times(of: record, timeZone: timeZone, locale: locale)]
        if let site = siteTimes(of: record, timeZone: timeZone, locale: locale) { lines.append(site) }
        lines.append(source(of: record))
        if !record.propertyAddress.isEmpty, record.propertyAddress != placeAddress {
            lines.append("At \(record.propertyAddress)")
        }
        let services = record.lines.map(\.name)
        lines.append(services.isEmpty ? "No services recorded" : services.joined(separator: ", "))
        if !record.routeName.isEmpty { lines.append("Route: \(record.routeName)") }
        if !record.notes.isEmpty { lines.append("Notes: \(record.notes)") }
        return lines
    }

    /// A photo's caption: before or after, its label if it has one
    /// (PhotoLabel: "Before, Damage"), and its time where known, said
    /// for where it came from: "taken" by PlowR's camera, or "file dated"
    /// for a library photo (a date that can be changed), "zone assumed"
    /// when the file gave none. The date and year too when it isn't the
    /// visit's day, so a photo from another storm or another year can't
    /// pass as this visit's.
    static func caption(of photo: StopPhoto, visitDay: Date, timeZone: TimeZone = .current,
                        locale: Locale = .current, calendar: Calendar = .current) -> String {
        let kind = [photo.kindLabel, photo.label].compactMap { $0 }.joined(separator: ", ")
        guard let taken = photo.capturedAt else { return kind }
        var time = Date.FormatStyle.dateTime.hour().minute().locale(locale)
        time.timeZone = timeZone
        var day = Date.FormatStyle.dateTime.month(.abbreviated).day().year().locale(locale)
        day.timeZone = timeZone
        let when = calendar.isDate(taken, inSameDayAs: visitDay)
            ? taken.formatted(time) : "\(taken.formatted(day)) \(taken.formatted(time))"
        switch photo.captureSource {
        case .camera: return "\(kind), taken \(when)"
        case .fileAssumedZone: return "\(kind), file dated \(when) (zone assumed)"
        case .file, nil: return "\(kind), file dated \(when)"
        }
    }

    /// The note at the end: what the times and photos are, and the zone.
    static func note(withWeather: Bool = false, withChecks: Bool = false, timeZone: TimeZone = .current) -> String {
        let zone = timeZone.localizedName(for: .generic, locale: .current) ?? timeZone.identifier
        let weather = withWeather
            ? " Weather figures are estimates from \(WeatherAttribution.markText) for the area within about "
                + "1 km: whole-day totals, before and after the visit, not measurements at the property, and not "
                + "available before 2022 or for today. Weather data sources: \(WeatherAttribution.legalPage)."
            : ""
        let checksNote = withChecks
            ? " A day below the contract's snow trigger was either checked on a route (Below Trigger saved on the "
                + "route screen at that stop; its GPS arrival, when caught, shows the phone was there) or marked by "
                + "hand, as each says."
            : ""
        return "About this report: it lists what was recorded in PlowR. A route stop's start is when it became the "
            + "current stop (the route started, or the previous stop was completed); its "
            + "completion is when it was marked done. Its minutes count from the GPS arrival when PlowR caught it "
            + "(\"GPS arrival to completion\"), otherwise from the start, which includes the drive there (\"including "
            + "travel\"). \"Arrived\" and \"Left\" are when the phone came into and "
            + "went out of an area \(about(SiteMonitor.radius)) around the property's pin, as iOS reported it, which can be a few "
            + "minutes late; \"not caught\" means it wasn't seen (location off or approximate, already inside when the "
            + "stop began, not seen leaving before the next stop was reached, or the next stop too close to tell "
            + "the two apart). Visits completed from the Schedule or logged by hand have no "
            + "recorded time. Records can be edited in PlowR after the work. Photos are shown with the visit they "
            + "were saved with. \"Taken\" is when PlowR's camera took it. \"File dated\" is the date stored in a "
            + "photo picked from the library, which can be changed, and \"zone assumed\" means the file gave no "
            + "time zone, so it was read in the phone's. A photo with no time is one whose time PlowR doesn't "
            + "know, and isn't shown to be from that visit.\(checksNote)\(weather) Times are \(zone). This is the "
            + "business's own record, not a certified or independent one, and not legal advice."
    }

    /// The report.
    /// `weather`: the estimates (VisitWeather). Not looked up (no pin), the
    /// report leaves weather out; failed, it says so once instead of
    /// showing every day without an estimate.
    static func pdf(client: Client, place: ReportPlace, period: Period, visits: [Visit], checks: [Check] = [],
                    profile: BusinessProfile?, weather: VisitWeather.Lookup = .notLookedUp, now: Date = .now) -> Data {
        PDFPageWriter.document(profile: profile) { page in
            page.header(title: title, subtitle: client.name, profile: profile)
            let day = Date.FormatStyle.dateTime.month(.wide).day().year()
            page.heading("Property")
            page.text(place.address.isEmpty ? place.label : place.address, .systemFont(ofSize: 11), gap: 10)
            page.heading("Period")
            page.text("\(period.label): \(period.start.formatted(day)) to \(period.end.formatted(day))",
                      .systemFont(ofSize: 11), gap: 10)
            page.heading("Summary")
            page.text(visits.count == 1 ? "1 visit recorded" : "\(visits.count) visits recorded", .systemFont(ofSize: 11), gap: 2)
            if !checks.isEmpty {
                page.text(checks.count == 1 ? "1 day below the contract's snow trigger"
                          : "\(checks.count) days below the contract's snow trigger", .systemFont(ofSize: 11), gap: 2)
            }
            if weather == .failed {
                page.text("Weather: couldn't be looked up when this report was made.", .systemFont(ofSize: 11),
                          PDFGenerator.inkMid, gap: 2)
            }
            page.y += 12
            page.heading("Visits")
            if visits.isEmpty {
                page.text("No work recorded at this property in this period.", .systemFont(ofSize: 11), PDFGenerator.inkMid)
            }
            for visit in visits {
                page.keep(70)
                let date = (visit.record.startedAt ?? visit.record.performedAt)
                    .formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                page.text(date, .systemFont(ofSize: 12, weight: .semibold), gap: 2)
                for line in lines(of: visit, placeAddress: place.address) { page.text(line, .systemFont(ofSize: 10.5), gap: 2) }
                if case .days(let days) = weather {
                    let key = VisitWeather.dayString(visit.record.startedAt ?? visit.record.performedAt)
                    page.text(VisitWeather.line(days[key]), .systemFont(ofSize: 10.5), PDFGenerator.inkMid, gap: 2)
                }
                if !visit.photos.isEmpty {
                    page.y += 4
                    // One visit's photos in memory at a time.
                    autoreleasepool {
                        page.photos(visit.photos.compactMap { photo in
                            UIImage(data: photo.imageData).map {
                            (image: $0, caption: caption(of: photo, visitDay: visit.record.startedAt ?? visit.record.performedAt))
                        }
                        })
                    }
                }
                page.y += 10
            }
            if !checks.isEmpty {
                page.y += 6
                page.heading("Below the Contract's Snow Trigger")
            }
            for entry in checks {
                page.keep(60)
                page.text(entry.check.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()),
                          .systemFont(ofSize: 12, weight: .semibold), gap: 2)
                for line in lines(of: entry) { page.text(line, .systemFont(ofSize: 10.5), gap: 2) }
                if case .days(let days) = weather {
                    page.text(VisitWeather.line(days[VisitWeather.dayString(entry.check.day)]), .systemFont(ofSize: 10.5),
                              PDFGenerator.inkMid, gap: 2)
                }
                if !entry.photos.isEmpty {
                    page.y += 4
                    autoreleasepool {
                        page.photos(entry.photos.compactMap { photo in
                            UIImage(data: photo.imageData).map {
                                (image: $0, caption: caption(of: photo, visitDay: entry.check.day))
                            }
                        })
                    }
                }
                page.y += 10
            }
            page.y += 10
            page.keep(60)
            page.text(note(withWeather: weather != .notLookedUp, withChecks: !checks.isEmpty), .systemFont(ofSize: 9),
                      PDFGenerator.inkMid, gap: 2)
            // A PlowR Pro report: no PlowR line, as on Pro's other documents.
            page.text("Prepared on \(now.formatted(day)).", .systemFont(ofSize: 9), PDFGenerator.inkMid)
        }
    }

    /// The shared file's name: "Service Report - Pat Smith - Winter 2026–27.pdf".
    static func fileName(client: Client, period: Period) -> String {
        let raw = "\(client.name) - \(period.label)"
        let safe = raw.map { "/\\:?*\"<>|".contains($0) ? "-" : $0 }
        return "Service Report - \(String(safe.prefix(80))).pdf"
    }
}
