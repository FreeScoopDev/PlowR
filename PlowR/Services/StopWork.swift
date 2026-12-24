import Foundation

/// The work done at one stop of one run, as a plain value: whose place it
/// was, which run and route did it, and when. The Service Log finds and
/// fills a stop's record from this (`ServiceLog.recordStop`), never from the
/// `RouteStop` itself, so work whose stop, route, or client is no longer in
/// this database can be recorded by the same rules, and finds the same record
/// and the same visit. (A series isn't continued for a client who is gone.)
///
/// What was done there (services and notes) isn't in it: that is put on the
/// record afterwards, by whoever knows it.
struct StopWork: Equatable {
    /// The run and the stop: together they are the job's identity, and don't
    /// change at midnight.
    var run: UUID
    var stop: UUID
    /// The client's ID and name, as the log keeps them. **A client deleted
    /// since keeps their ID here**, as the past visits and jobs kept on a
    /// delete do: the work stays with that client's other records and finds
    /// the visit kept for that day. Nobody is billed for it, because billing
    /// asks for a client on file. Empty only for a stop that never had a
    /// client (a custom one): that work is never matched to a visit.
    private(set) var clientID: String
    var clientName: String
    /// The place, as the log keeps it: always `Place.id`, the client's own ID
    /// for their main one, whatever `init` was given.
    private(set) var propertyID: String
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
    /// Done by a helper, on their own phone: it never takes over a record
    /// another run is still filling in (`ServiceLog.visitForStop`).
    var isHelpers = false

    /// The day the work is matched to a visit by (`ServiceLog.matchDay`).
    var matchDay: Date { ServiceLog.matchDay(startedAt, runDay) }

    /// `propertyID` as a stop, a visit, or a helper's report has it: empty for
    /// the client's main place. It is resolved here, the one way in, so work
    /// at the main place always finds the main place's visit.
    init(run: UUID, stop: UUID, clientID: String, clientName: String, propertyID: String, address: String,
         isBillable: Bool, routeID: String, routeName: String, runDay: Date?, startedAt: Date,
         finishedAt: Date, minutes: Double, isHelpers: Bool = false) {
        self.run = run
        self.stop = stop
        self.clientID = clientID
        self.clientName = clientName
        self.propertyID = Place.id(clientID: clientID, propertyID: propertyID)
        self.address = address
        self.isBillable = isBillable
        self.routeID = routeID
        self.routeName = routeName
        self.runDay = runDay
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.minutes = minutes
        self.isHelpers = isHelpers
    }
}

extension StopWork {
    /// The work at one of this database's own stops. Leave out `finishedAt`
    /// and `minutes` for a stop that isn't completed yet.
    init(_ stop: RouteStop, of client: Client, run: UUID, startedAt: Date, runDay: Date?,
         finishedAt: Date? = nil, minutes: Double = 0) {
        self.init(run: run, stop: stop.id, clientID: client.id.uuidString, clientName: client.name,
                  propertyID: stop.propertyID, address: stop.clientAddress,
                  isBillable: !client.isComped, routeID: stop.route?.id.uuidString ?? "",
                  routeName: stop.route?.name ?? "", runDay: runDay, startedAt: startedAt,
                  finishedAt: finishedAt ?? startedAt, minutes: minutes)
    }
    /// The work of a job already recorded from a run, as the job has it now.
    /// nil if it doesn't say which run and stop it was.
    init?(finished job: ServiceRecord) {
        guard let run = UUID(uuidString: job.runID), let stop = UUID(uuidString: job.stopID) else { return nil }
        self.init(run: run, stop: stop, clientID: job.clientID, clientName: job.clientName, propertyID: job.propertyID,
                  address: job.propertyAddress, isBillable: job.isBillable, routeID: job.routeID, routeName: job.routeName,
                  runDay: job.runDay, startedAt: job.startedAt ?? job.performedAt, finishedAt: job.performedAt,
                  minutes: job.minutes, isHelpers: !job.crewReportID.isEmpty)
    }
}
