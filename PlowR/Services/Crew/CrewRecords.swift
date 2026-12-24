import CryptoKit
import Foundation

// The typed values of the crew zone's records, one per record type. Each
// turns into a `CrewRecord` (`record`) and back (`init(record:)`). An
// optional field left out reads as its default; an ID can't be left out.

// MARK: - Written by the business's devices (CrewProjector)

/// The business, as crew see it: its name and phone, whether crew may start
/// routes (`crewActive`: the owner's PlowR Pro), and the oldest PlowR that
/// can run its routes. One record, named `business`.
nonisolated struct CrewBusiness: CrewRecordValue {
    static let recordType = CrewRecordType.business
    static let recordName = "business"

    /// Which business the zone belongs to (`id(for:)`): an iCloud account
    /// has one crew zone, and it holds one business. Empty on a record
    /// written before the field existed.
    var businessID: String
    var companyName: String
    var phone: String
    var crewActive: Bool
    var minimumAppVersion: String

    var recordName: String { Self.recordName }

    var fieldValues: [String: CrewValue] {
        ["businessID": .text(businessID), "companyName": .text(companyName), "phone": .text(phone),
         "crewActive": .bool(crewActive), "minimumAppVersion": .text(minimumAppVersion)]
    }

    /// A business's ID as crew sharing writes it: 32 hex characters of a
    /// digest of its `operatorID`. Never the `operatorID` itself, which is
    /// the Sign in with Apple ID, and every helper can read the zone. Also
    /// the name of the business's folder on this device (`CrewSyncFiles`).
    static func id(for operatorID: String) -> String {
        let digest = SHA256.hash(data: Data(operatorID.utf8)).map { String(format: "%02x", $0) }.joined()
        return String(digest.prefix(32))
    }

    init(businessID: String, companyName: String, phone: String, crewActive: Bool, minimumAppVersion: String) {
        self.businessID = businessID
        self.companyName = companyName
        self.phone = phone
        self.crewActive = crewActive
        self.minimumAppVersion = minimumAppVersion
    }

    init(checked record: CrewRecord) throws {
        guard record.name == Self.recordName else { throw CrewDecodeError.missingField("name") }
        businessID = record.text("businessID") ?? ""
        companyName = record.text("companyName") ?? ""
        phone = record.text("phone") ?? ""
        // Not said: not active. Crew never start a route on a guess.
        crewActive = record.bool("crewActive") ?? false
        minimumAppVersion = record.text("minimumAppVersion") ?? ""
    }
}

/// A route shared with crew.
nonisolated struct CrewRoute: CrewRecordValue {
    static let recordType = CrewRecordType.route

    var routeID: String
    var name: String
    var createdAt: Date

    var recordName: String { Self.recordType.name(routeID) }

    var fieldValues: [String: CrewValue] {
        ["routeID": .text(routeID), "name": .text(name), "createdAt": .date(createdAt)]
    }

    init(routeID: String, name: String, createdAt: Date) {
        self.routeID = routeID
        self.name = name
        self.createdAt = createdAt
    }

    init(checked record: CrewRecord) throws {
        routeID = try record.requiredText("routeID")
        name = record.text("name") ?? ""
        createdAt = record.date("createdAt") ?? .distantPast
    }
}

/// A stop on a shared route: the stop's own copies of where and who, its
/// notes, and the services it needs, already resolved (`StopServices`), so
/// a crew phone needs no client record.
nonisolated struct CrewStop: CrewRecordValue {
    static let recordType = CrewRecordType.stop

    var stopID: String
    var routeID: String
    var order: Int
    var clientID: String
    var propertyID: String
    var name: String
    var phone: String
    var address: String
    var latitude: Double
    var longitude: Double
    var isCustomStop: Bool
    var targetMinutes: Int
    var stopNotes: String
    var placeNotes: String
    var equipmentNotes: String
    var expectedServiceIDs: [String]

    var recordName: String { Self.recordType.name(stopID) }

    var fieldValues: [String: CrewValue] {
        ["stopID": .text(stopID), "routeID": .text(routeID), "order": .whole(order),
         "clientID": .text(clientID), "propertyID": .text(propertyID), "name": .text(name),
         "phone": .text(phone), "address": .text(address), "latitude": .decimal(latitude),
         "longitude": .decimal(longitude), "isCustomStop": .bool(isCustomStop),
         "targetMinutes": .whole(targetMinutes), "stopNotes": .text(stopNotes),
         "placeNotes": .text(placeNotes), "equipmentNotes": .text(equipmentNotes),
         "expectedServiceIDs": .textList(expectedServiceIDs)]
    }

    init(stopID: String, routeID: String, order: Int, clientID: String, propertyID: String, name: String,
         phone: String, address: String, latitude: Double, longitude: Double, isCustomStop: Bool,
         targetMinutes: Int, stopNotes: String, placeNotes: String, equipmentNotes: String,
         expectedServiceIDs: [String]) {
        self.stopID = stopID
        self.routeID = routeID
        self.order = order
        self.clientID = clientID
        self.propertyID = propertyID
        self.name = name
        self.phone = phone
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.isCustomStop = isCustomStop
        self.targetMinutes = targetMinutes
        self.stopNotes = stopNotes
        self.placeNotes = placeNotes
        self.equipmentNotes = equipmentNotes
        self.expectedServiceIDs = expectedServiceIDs
    }

    init(checked record: CrewRecord) throws {
        stopID = try record.requiredText("stopID")
        routeID = try record.requiredText("routeID")
        order = record.whole("order") ?? 0
        clientID = record.text("clientID") ?? ""
        propertyID = record.text("propertyID") ?? ""
        name = record.text("name") ?? ""
        phone = record.text("phone") ?? ""
        address = record.text("address") ?? ""
        latitude = record.decimal("latitude") ?? 0
        longitude = record.decimal("longitude") ?? 0
        isCustomStop = record.bool("isCustomStop") ?? false
        targetMinutes = record.whole("targetMinutes") ?? 0
        stopNotes = record.text("stopNotes") ?? ""
        placeNotes = record.text("placeNotes") ?? ""
        equipmentNotes = record.text("equipmentNotes") ?? ""
        expectedServiceIDs = record.textList("expectedServiceIDs") ?? []
    }
}

/// A service on the catalog, by name only: never its price.
nonisolated struct CrewService: CrewRecordValue {
    static let recordType = CrewRecordType.service

    var serviceID: String
    var name: String
    var category: String
    var unitType: String
    var unitLabel: String
    var isActive: Bool
    var sortOrder: Int

    var recordName: String { Self.recordType.name(serviceID) }

    var fieldValues: [String: CrewValue] {
        ["serviceID": .text(serviceID), "name": .text(name), "category": .text(category),
         "unitType": .text(unitType), "unitLabel": .text(unitLabel), "isActive": .bool(isActive),
         "sortOrder": .whole(sortOrder)]
    }

    init(serviceID: String, name: String, category: String, unitType: String, unitLabel: String,
         isActive: Bool, sortOrder: Int) {
        self.serviceID = serviceID
        self.name = name
        self.category = category
        self.unitType = unitType
        self.unitLabel = unitLabel
        self.isActive = isActive
        self.sortOrder = sortOrder
    }

    init(checked record: CrewRecord) throws {
        serviceID = try record.requiredText("serviceID")
        name = record.text("name") ?? ""
        category = record.text("category") ?? "custom"
        unitType = record.text("unitType") ?? "flat"
        unitLabel = record.text("unitLabel") ?? ""
        isActive = record.bool("isActive") ?? true
        sortOrder = record.whole("sortOrder") ?? 0
    }
}

/// The business's answer to a crew member's stop report: imported, as which
/// Service Log record, and any problem (changed after invoicing). Named after
/// the report it answers, so each report has one.
nonisolated struct CrewReceipt: CrewRecordValue {
    static let recordType = CrewRecordType.receipt

    /// The record name of the `CrewStopReport` it answers, or of a `CrewPhoto`
    /// the owner has deleted.
    var reportID: String
    var importedAt: Date
    var serviceRecordID: String
    var problem: String
    /// The version of the report the business took in (`CrewStopReport.revision`).
    var revision: Int

    var recordName: String { Self.recordType.name(reportID) }

    var fieldValues: [String: CrewValue] {
        ["reportID": .text(reportID), "importedAt": .date(importedAt),
         "serviceRecordID": .text(serviceRecordID), "problem": .text(problem), "revision": .whole(revision)]
    }

    init(reportID: String, importedAt: Date, serviceRecordID: String, problem: String = "", revision: Int = 0) {
        self.reportID = reportID
        self.importedAt = importedAt
        self.serviceRecordID = serviceRecordID
        self.problem = problem
        self.revision = revision
    }

    init(checked record: CrewRecord) throws {
        reportID = try record.requiredText("reportID")
        importedAt = record.date("importedAt") ?? .distantPast
        serviceRecordID = record.text("serviceRecordID") ?? ""
        problem = record.text("problem") ?? ""
        revision = record.whole("revision") ?? 0
    }
}

// MARK: - Written by a crew member (each only their own)

/// A crew member's run of a route: who, when, and how far along.
nonisolated struct CrewRun: CrewRecordValue {
    static let recordType = CrewRecordType.run

    var runID: String
    var routeID: String
    /// The route's name when the run started, for a route deleted since.
    /// Empty when not said, as on a record from before the field existed.
    var routeName: String
    var memberID: String
    var memberName: String
    var startedAt: Date
    var endedAt: Date?
    var currentStopID: String
    var completedCount: Int
    /// The run's stops, so "stop 4 of 12" needs no other record. 0 when not said.
    var totalStops: Int
    var updatedAt: Date

    var recordName: String { Self.recordType.name(runID) }

    var fieldValues: [String: CrewValue] {
        var fields: [String: CrewValue] = [
            "runID": .text(runID), "routeID": .text(routeID), "routeName": .text(routeName),
            "memberID": .text(memberID), "memberName": .text(memberName), "startedAt": .date(startedAt),
            "currentStopID": .text(currentStopID), "completedCount": .whole(completedCount),
            "totalStops": .whole(totalStops), "updatedAt": .date(updatedAt)
        ]
        if let endedAt { fields["endedAt"] = .date(endedAt) }
        return fields
    }

    init(runID: String, routeID: String, routeName: String = "", memberID: String, memberName: String,
         startedAt: Date, endedAt: Date? = nil, currentStopID: String = "", completedCount: Int = 0,
         totalStops: Int = 0, updatedAt: Date) {
        self.runID = runID
        self.routeID = routeID
        self.routeName = routeName
        self.memberID = memberID
        self.memberName = memberName
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.currentStopID = currentStopID
        self.completedCount = completedCount
        self.totalStops = totalStops
        self.updatedAt = updatedAt
    }

    init(checked record: CrewRecord) throws {
        runID = try record.requiredText("runID")
        routeID = try record.requiredText("routeID")
        memberID = try record.requiredText("memberID")
        memberName = record.text("memberName") ?? ""
        startedAt = record.date("startedAt") ?? .distantPast
        endedAt = record.date("endedAt")
        currentStopID = record.text("currentStopID") ?? ""
        completedCount = record.whole("completedCount") ?? 0
        routeName = record.text("routeName") ?? ""
        totalStops = record.whole("totalStops") ?? 0
        updatedAt = record.date("updatedAt") ?? startedAt
    }
}

/// What a crew member did at one stop on one run. It carries its own copies
/// of the client's name and address, so a report for a stop deleted since
/// still imports. Named `report-<runID>-<stopID>`: one per stop per run.
nonisolated struct CrewStopReport: CrewRecordValue {
    static let recordType = CrewRecordType.stopReport

    enum Outcome: String, CaseIterable {
        /// Serviced.
        case done
        /// Checked, below the contract's snow trigger: no visit.
        case belowTrigger
        /// Couldn't be serviced (`cantServiceReason` says why).
        case cantService
    }

    var runID: String
    var stopID: String
    var routeID: String
    var clientID: String
    var propertyID: String
    var clientName: String
    var address: String
    var outcome: Outcome
    var cantServiceReason: String
    var startedAt: Date?
    var finishedAt: Date?
    var minutes: Int
    var arrivedAt: Date?
    var leftAt: Date?
    var completedServiceIDs: [String]
    /// How many, for each of `completedServiceIDs` in the same order: "4"
    /// for a service counted in units, empty text where none was entered.
    /// A count of work, never an amount of money.
    var quantities: [String]
    /// What each of `completedServiceIDs` was called, in the same order, so
    /// one deleted from the catalog since can still be named. Empty text
    /// where the name wasn't known.
    var serviceNames: [String]
    /// Names only: what was done that isn't on the catalog. Never a price.
    var customItemNames: [String]
    var notes: String
    var memberID: String
    var memberName: String
    var appVersion: String
    /// Which version of the report this is, from 1. Only `CrewOutbox` sets
    /// it: up with every change to what the report says, Undo included, and
    /// never down. 0: written before versions were counted.
    var revision: Int

    static func recordName(runID: String, stopID: String) -> String {
        recordType.name("\(runID)-\(stopID)")
    }

    var recordName: String { Self.recordName(runID: runID, stopID: stopID) }

    var fieldValues: [String: CrewValue] {
        var fields: [String: CrewValue] = [
            "runID": .text(runID), "stopID": .text(stopID), "routeID": .text(routeID),
            "clientID": .text(clientID), "propertyID": .text(propertyID), "clientName": .text(clientName),
            "address": .text(address), "outcome": .text(outcome.rawValue),
            "cantServiceReason": .text(cantServiceReason), "minutes": .whole(minutes),
            "completedServiceIDs": .textList(completedServiceIDs), "quantities": .textList(quantities),
            "serviceNames": .textList(serviceNames), "customItemNames": .textList(customItemNames),
            "notes": .text(notes), "memberID": .text(memberID), "memberName": .text(memberName),
            "appVersion": .text(appVersion), "revision": .whole(revision)
        ]
        if let startedAt { fields["startedAt"] = .date(startedAt) }
        if let finishedAt { fields["finishedAt"] = .date(finishedAt) }
        if let arrivedAt { fields["arrivedAt"] = .date(arrivedAt) }
        if let leftAt { fields["leftAt"] = .date(leftAt) }
        return fields
    }

    init(runID: String, stopID: String, routeID: String, clientID: String, propertyID: String = "",
         clientName: String, address: String, outcome: Outcome, cantServiceReason: String = "",
         startedAt: Date? = nil, finishedAt: Date? = nil, minutes: Int = 0, arrivedAt: Date? = nil,
         leftAt: Date? = nil, completedServiceIDs: [String] = [], quantities: [String] = [],
         serviceNames: [String] = [], customItemNames: [String] = [],
         notes: String = "", memberID: String, memberName: String, appVersion: String, revision: Int = 0) {
        self.runID = runID
        self.stopID = stopID
        self.routeID = routeID
        self.clientID = clientID
        self.propertyID = propertyID
        self.clientName = clientName
        self.address = address
        self.outcome = outcome
        self.cantServiceReason = cantServiceReason
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.minutes = minutes
        self.arrivedAt = arrivedAt
        self.leftAt = leftAt
        self.completedServiceIDs = completedServiceIDs
        self.quantities = quantities
        self.serviceNames = serviceNames
        self.customItemNames = customItemNames
        self.notes = notes
        self.memberID = memberID
        self.memberName = memberName
        self.appVersion = appVersion
        self.revision = revision
    }

    init(checked record: CrewRecord) throws {
        runID = try record.requiredText("runID")
        stopID = try record.requiredText("stopID")
        memberID = try record.requiredText("memberID")
        // What happened at the stop is never guessed: an outcome this format
        // doesn't have (or none) is refused, not read as done.
        let rawOutcome = try record.requiredText("outcome")
        guard let outcome = Outcome(rawValue: rawOutcome) else {
            throw CrewDecodeError.unknownValue(field: "outcome", value: rawOutcome)
        }
        self.outcome = outcome
        routeID = record.text("routeID") ?? ""
        clientID = record.text("clientID") ?? ""
        propertyID = record.text("propertyID") ?? ""
        clientName = record.text("clientName") ?? ""
        address = record.text("address") ?? ""
        cantServiceReason = record.text("cantServiceReason") ?? ""
        startedAt = record.date("startedAt")
        finishedAt = record.date("finishedAt")
        minutes = record.whole("minutes") ?? 0
        arrivedAt = record.date("arrivedAt")
        leftAt = record.date("leftAt")
        completedServiceIDs = record.textList("completedServiceIDs") ?? []
        quantities = record.textList("quantities") ?? []
        serviceNames = record.textList("serviceNames") ?? []
        customItemNames = record.textList("customItemNames") ?? []
        notes = record.text("notes") ?? ""
        memberName = record.text("memberName") ?? ""
        appVersion = record.text("appVersion") ?? ""
        revision = record.whole("revision") ?? 0
    }
}

/// A photo a crew member took for a stop report. The picture itself is a
/// file, which the crew sync carries beside the record; these are its
/// fields.
nonisolated struct CrewPhoto: CrewRecordValue {
    static let recordType = CrewRecordType.photo

    /// The photo's own ID, the end of its record name.
    var photoID: String
    /// The record name of the `CrewStopReport` it belongs to.
    var reportID: String
    var isBefore: Bool
    var takenAt: Date
    var capturedAt: Date?
    /// Where `capturedAt` came from (`CaptureSource`'s value), so a report
    /// can say so as it does for the business's own. Empty when not known.
    var captureSource: String
    var caption: String

    var recordName: String { Self.recordType.name(photoID) }

    var fieldValues: [String: CrewValue] {
        var fields: [String: CrewValue] = [
            "reportID": .text(reportID), "isBefore": .bool(isBefore), "takenAt": .date(takenAt),
            "captureSource": .text(captureSource), "caption": .text(caption)
        ]
        if let capturedAt { fields["capturedAt"] = .date(capturedAt) }
        return fields
    }

    init(photoID: String, reportID: String, isBefore: Bool, takenAt: Date, capturedAt: Date? = nil,
         captureSource: String = "", caption: String = "") {
        self.photoID = photoID
        self.reportID = reportID
        self.isBefore = isBefore
        self.takenAt = takenAt
        self.capturedAt = capturedAt
        self.captureSource = captureSource
        self.caption = caption
    }

    init(checked record: CrewRecord) throws {
        guard let photoID = Self.recordType.id(fromName: record.name) else {
            throw CrewDecodeError.missingField("name")
        }
        self.photoID = photoID
        reportID = try record.requiredText("reportID")
        isBefore = record.bool("isBefore") ?? false
        takenAt = record.date("takenAt") ?? .distantPast
        capturedAt = record.date("capturedAt")
        captureSource = record.text("captureSource") ?? ""
        caption = record.text("caption") ?? ""
    }
}
