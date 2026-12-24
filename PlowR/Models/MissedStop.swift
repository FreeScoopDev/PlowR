import Foundation
import SwiftData

/// A stop a helper couldn't service, and why, from their report
/// (`CrewImporter`). It is no visit and no job: it is never billed, doesn't
/// complete the day's visit, and isn't in the Service Report. It is kept here
/// and not on the route's stop, which the owner may be running themselves.
@Model
final class MissedStop {
    var id: UUID = UUID()
    var operatorID: String = ""
    var clientID: String = ""
    /// A copy of the client's name when it came in.
    var clientName: String = ""
    /// The place (Place.id) it's for, and its address as the helper had it.
    var placeID: String = ""
    var address: String = ""
    /// The day it's for, at its start: the run's, as on a `TriggerCheck`.
    var day: Date = Date()
    /// When the helper said so.
    var reportedAt: Date = Date()
    var arrivedAt: Date?
    var reason: String = ""
    var note: String = ""
    var runID: String = ""
    var stopID: String = ""
    var routeID: String = ""
    var routeName: String = ""
    /// The helper, as on a job (`ServiceRecord.performedByID`).
    var performedByID: String = ""
    var performedByName: String = ""
    /// The version of the report it says (`CrewStopReport.revision`), as a
    /// job's `takenIn` has. 0: it isn't known.
    var crewReportRevision: Int = 0
    var createdAt: Date = Date()

    init(operatorID: String, clientID: String, clientName: String, placeID: String, day: Date) {
        self.operatorID = operatorID
        self.clientID = clientID
        self.clientName = clientName
        self.placeID = placeID
        self.day = day
    }
}
