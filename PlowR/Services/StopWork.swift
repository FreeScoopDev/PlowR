import Foundation

/// The work done at one stop of one run, as a plain value: whose place it
/// was, which run and route did it, and when. The Service Log finds and
/// fills a stop's record from this (`ServiceLog.recordStop`), never from the
/// `RouteStop` itself, so work whose stop, route, or client is no longer in
/// this database can be recorded by the same rules, and finds the same record
/// and the same visit.
///
/// What was done there (services and notes) isn't in it: that is put on the
/// record afterwards, by whoever knows it.
struct StopWork: Equatable {
    /// The run and the stop: together they are the job's identity, and don't
    /// change at midnight.
    var run: UUID
    var stop: UUID
    /// The client's ID and name, as the log keeps them. An empty ID is no
    /// client on file: that work is never matched to a visit.
    var clientID: String
    var clientName: String
    /// The place, as the log keeps it (`Place.id`): the client's own ID for
    /// their main one.
    var propertyID: String
    /// The address the work was at.
    var address: String
    /// Whether a record made for it goes on a bill: false for a comped
    /// client. A record that exists already keeps its own answer.
    var isBillable: Bool
    /// Empty for a stop on no route.
    var routeID: String
    var routeName: String
    /// The day the run belongs to (`ActiveRouteStore.runDay`), when known.
    var runDay: Date?
    var startedAt: Date
    /// When it was finished. The start, for a stop not completed yet.
    var finishedAt: Date
    var minutes: Double

    /// The day the work is matched to a visit by (`ServiceLog.matchDay`).
    var matchDay: Date { ServiceLog.matchDay(startedAt, runDay) }
}

extension StopWork {
    /// The work at one of this database's own stops. Leave out `finishedAt`
    /// and `minutes` for a stop that isn't completed yet.
    init(_ stop: RouteStop, of client: Client, run: UUID, startedAt: Date, runDay: Date?,
         finishedAt: Date? = nil, minutes: Double = 0) {
        self.init(run: run, stop: stop.id, clientID: client.id.uuidString, clientName: client.name,
                  propertyID: Place.id(of: client, propertyID: stop.propertyID), address: stop.clientAddress,
                  isBillable: !client.isComped, routeID: stop.route?.id.uuidString ?? "",
                  routeName: stop.route?.name ?? "", runDay: runDay, startedAt: startedAt,
                  finishedAt: finishedAt ?? startedAt, minutes: minutes)
    }
}
