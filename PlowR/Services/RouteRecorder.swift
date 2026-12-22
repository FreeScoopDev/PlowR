import Foundation
import SwiftData

/// What a route in progress writes down, apart from where the run is.
///
/// `ActiveRouteStore` keeps the position (the current stop, its timer, the
/// checkpoint, what can be undone) and reads only the route's own models: the
/// route and its stops. Everything written about the work, and every other
/// model read for it, goes through here, so the store can run on a database
/// that holds nothing but routes. The app's store has `BusinessRecorder`.
///
/// `context` is the store's; nil while it has none (not configured yet).
protocol RouteRecorder {
    /// A stop was completed: writes the visit. Called before the route moves
    /// on. `.refused`: it couldn't be written down, so the stop isn't done
    /// and the route stays where it is.
    func complete(_ work: CompletedStop, in context: ModelContext?) -> RecordOutcome
    /// A stop is about to be passed with no visit. False refuses, as above.
    func pass(_ work: PassedStop, in context: ModelContext?) -> Bool
    /// The crew was seen leaving a stop completed earlier. True when it went
    /// on that stop's record, for the store to save.
    func departed(run: UUID, stop: UUID, at time: Date, in context: ModelContext?) -> Bool

    /// A check kept at this stop on this run that completing the stop contradicts.
    func contradictedCheck(at stop: UUID, run: UUID?, in context: ModelContext) -> (any ContradictedCheck)?
    /// Deletes the check a checkpoint named (`Checkpoint.heldCheckID`). True
    /// when there was one, for the store to save.
    func deleteCheck(_ id: UUID, in context: ModelContext) -> Bool
    /// Whether this run has written anything yet; nil when that can't be read.
    func hasRecorded(run: UUID, in context: ModelContext) -> Bool?

    /// The run began, its position changed (a stop done, passed or undone, or
    /// the route changed under it), and it ended.
    func runStarted(_ run: RunPosition)
    func runMoved(_ run: RunPosition)
    func runEnded(_ run: RunPosition)
    /// A run saved by an earlier launch that can't come back: its route went
    /// while the app was closed, or everything here is being erased.
    func savedRunDropped(_ run: UUID, at time: Date)
}

/// A stop as it's completed, with what the store knows of the work there.
struct CompletedStop {
    var stop: RouteStop
    /// The services the "Done:" button named (`completeCurrentStop`).
    var services: [String]
    var operatorID: String?
    var runID: UUID?
    /// `ActiveRouteStore.runDay`.
    var runDay: Date?
    /// When the stop became current, and when it was completed.
    var startedAt: Date
    var finishedAt: Date
    var minutes: Double
    var site: SiteTimes
    var calendar: Calendar
}

/// A stop as it's passed with no visit, with what the store knows of the
/// time there.
struct PassedStop {
    var stop: RouteStop
    var why: PassReason
    var runID: UUID?
    /// When the stop became current, and when it was passed.
    var startedAt: Date?
    var passedAt: Date
    var site: SiteTimes
}

/// Why a stop was passed with no visit.
enum PassReason: Equatable {
    case belowTrigger
    case cantService(reason: String)
}

enum RecordOutcome {
    case recorded(RecordedStop)
    case refused
}

/// What completing a stop wrote, as far as the store needs to know.
struct RecordedStop {
    /// The services put on the stop that weren't there before: Undo takes
    /// them back off.
    var servicesAdded: [String] = []
    /// There's a record a departure seen later could go on.
    var awaitsDeparture = false
    /// How to take it back; nil when nothing but the stop's time was written.
    var completion: (any RecordedCompletion)?
}

/// What a completion wrote down, for Undo. In memory only.
protocol RecordedCompletion {
    /// Whether what was written was deleted or written to since, leaving out
    /// its departure time. Read by the screen, so its Undo bar follows it.
    var fieldsChanged: Bool { get }
    /// The same, or photos added to it since.
    func isChanged(in context: ModelContext?) -> Bool
    /// Puts everything written back as it was.
    func undo(in context: ModelContext?)
}

/// A check a completion contradicts, held until it can't be undone.
protocol ContradictedCheck {
    var id: UUID { get }
    /// Gone already (deleted by something else).
    var isDeleted: Bool { get }
    func delete(in context: ModelContext)
}

/// Where a run is, without its models: they may be deleted by the time it ends.
struct RunPosition: Equatable {
    var runID: UUID
    var startedAt: Date
    var at: Date
    var progress: RouteProgress
}

/// What every screen says of a stop its recorder couldn't write down.
nonisolated enum StopNotSaved {
    static let title = "Couldn't save this job"
    static let text = "PlowR couldn't save it on this phone, so the stop is not marked done. Free up some space, then try again."
}
