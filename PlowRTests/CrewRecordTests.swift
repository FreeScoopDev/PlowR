import Foundation
import Testing
@testable import PlowR

/// The crew record format: every type round-trips, and a record from
/// another version is read without crashing or guessing.
struct CrewRecordTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static let business = CrewBusiness(businessID: CrewBusiness.id(for: "op"), companyName: "Pat's Lawn & Snow", phone: "603-555-0100", crewActive: true,
                                       minimumAppVersion: "2.2.0")
    static let route = CrewRoute(routeID: UUID().uuidString, name: "Monday", createdAt: start)
    static let stop = CrewStop(stopID: UUID().uuidString, routeID: UUID().uuidString, order: 3,
                               clientID: UUID().uuidString, propertyID: "", name: "Pat", phone: "555",
                               address: "1 Main St", latitude: 43.2, longitude: -71.5, isCustomStop: false,
                               targetMinutes: 12, stopNotes: "Dog", placeNotes: "Gate 4411",
                               equipmentNotes: "Blower", expectedServiceIDs: ["a", "b"])
    static let service = CrewService(serviceID: UUID().uuidString, name: "Mowing", category: "lawn",
                                     unitType: "flat", unitLabel: "", isActive: false, sortOrder: 4)
    static let receipt = CrewReceipt(reportID: "report-r-s", importedAt: start, serviceRecordID: "x",
                                     problem: "changed after invoicing")
    static let run = CrewRun(runID: "r", routeID: "route", memberID: "m", memberName: "Mike", startedAt: start,
                             endedAt: start.addingTimeInterval(3_600), currentStopID: "s", completedCount: 2,
                             updatedAt: start.addingTimeInterval(60))
    static let report = CrewStopReport(runID: "r", stopID: "s", routeID: "route", clientID: "c", propertyID: "p",
                                       clientName: "Pat", address: "1 Main St", outcome: .cantService,
                                       cantServiceReason: "Blocked", startedAt: start,
                                       finishedAt: start.addingTimeInterval(600), minutes: 10,
                                       arrivedAt: start, leftAt: start.addingTimeInterval(700),
                                       completedServiceIDs: ["a"], customItemNames: ["Extra salt"],
                                       notes: "Ice", memberID: "m", memberName: "Mike", appVersion: "2.2.0")
    static let photo = CrewPhoto(photoID: UUID().uuidString, reportID: "report-r-s", isBefore: true,
                                 takenAt: start, capturedAt: start, caption: "Before")

    // MARK: Round trips

    @Test func everyTypeRoundTrips() throws {
        let business = try CrewBusiness(record: Self.business.record)
        let route = try CrewRoute(record: Self.route.record)
        let stop = try CrewStop(record: Self.stop.record)
        let service = try CrewService(record: Self.service.record)
        let receipt = try CrewReceipt(record: Self.receipt.record)
        let run = try CrewRun(record: Self.run.record)
        let report = try CrewStopReport(record: Self.report.record)
        let photo = try CrewPhoto(record: Self.photo.record)
        #expect(business == Self.business)
        #expect(route == Self.route)
        #expect(stop == Self.stop)
        #expect(service == Self.service)
        #expect(receipt == Self.receipt)
        #expect(run == Self.run)
        #expect(report == Self.report)
        #expect(photo == Self.photo)
    }

    @Test func theFieldsForRunningARouteRoundTrip() throws {
        var run = Self.run
        run.routeName = "Monday"
        run.totalStops = 12
        var report = Self.report
        report.completedServiceIDs = ["a", "b"]
        report.quantities = ["4", ""]
        report.serviceNames = ["Mowing", ""]
        report.revision = 7
        var receipt = Self.receipt
        receipt.revision = 7
        var photo = Self.photo
        photo.captureSource = "camera"
        #expect(try CrewRun(record: run.record) == run)
        #expect(try CrewStopReport(record: report.record) == report)
        #expect(try CrewReceipt(record: receipt.record) == receipt)
        #expect(try CrewPhoto(record: photo.record) == photo)
    }

    /// Written before those fields existed.
    @Test func aRecordWithoutThoseFieldsIsRead() throws {
        var run = Self.run.record
        run.fields["routeName"] = nil
        run.fields["totalStops"] = nil
        var report = Self.report.record
        for field in ["quantities", "serviceNames", "revision"] { report.fields[field] = nil }
        var receipt = Self.receipt.record
        receipt.fields["revision"] = nil
        var photo = Self.photo.record
        photo.fields["captureSource"] = nil
        #expect(try CrewRun(record: run) == Self.run)
        #expect(try CrewStopReport(record: report) == Self.report && Self.report.revision == 0)
        #expect(try CrewReceipt(record: receipt) == Self.receipt && Self.receipt.revision == 0)
        #expect(try CrewPhoto(record: photo) == Self.photo)
    }

    @Test func everyOutcomeRoundTrips() throws {
        for outcome in CrewStopReport.Outcome.allCases {
            var report = Self.report
            report.outcome = outcome
            let back = try CrewStopReport(record: report.record)
            #expect(back.outcome == outcome)
        }
    }

    @Test func recordsAreNamedByTypeAndID() {
        #expect(Self.business.record.name == "business")
        #expect(Self.route.record.name == "route-\(Self.route.routeID)")
        #expect(Self.stop.record.name == "stop-\(Self.stop.stopID)")
        #expect(Self.service.record.name == "service-\(Self.service.serviceID)")
        #expect(Self.run.record.name == "run-r")
        #expect(Self.report.record.name == "report-r-s")
        #expect(Self.photo.record.name == "photo-\(Self.photo.photoID)")
        #expect(Self.receipt.record.name == "receipt-report-r-s")
        #expect(Self.stop.record.type == "CrewStop")
        #expect(Self.stop.record.whole("format") == CrewFormat.current)
    }

    // MARK: Other versions

    @Test func aMissingOptionalFieldTakesItsDefault() throws {
        var record = Self.run.record
        record.fields["endedAt"] = nil
        record.fields["currentStopID"] = nil
        record.fields["completedCount"] = nil
        record.fields[CrewFormat.field] = nil
        let run = try CrewRun(record: record)
        #expect(run.endedAt == nil)
        #expect(run.currentStopID == "")
        #expect(run.completedCount == 0)
        #expect(run.memberName == "Mike")
    }

    @Test func aBusinessWithoutCrewActiveIsNotActive() throws {
        var record = Self.business.record
        record.fields["crewActive"] = nil
        let business = try CrewBusiness(record: record)
        #expect(business.crewActive == false)
    }

    @Test func anUnknownExtraFieldIsIgnored() throws {
        var record = Self.stop.record
        record.fields["somethingNewer"] = .text("hello")
        record.fields["latitude"] = .whole(43)
        let stop = try CrewStop(record: record)
        #expect(stop.name == "Pat")
        #expect(stop.latitude == 43)
    }

    @Test func aFieldOfAnotherKindReadsAsMissing() throws {
        var record = Self.stop.record
        record.fields["order"] = .text("three")
        let stop = try CrewStop(record: record)
        #expect(stop.order == 0)
    }

    @Test func aLaterFormatNeedsANewerPlowR() {
        var record = Self.stop.record
        record.fields[CrewFormat.field] = .whole(CrewFormat.current + 1)
        #expect(throws: CrewDecodeError.needsNewerPlowR(format: CrewFormat.current + 1)) {
            try CrewStop(record: record)
        }
    }

    @Test func aFormatOfAnotherKindIsRefusedNotReadAsTheFirst() {
        let wrongKinds: [CrewValue] = [.decimal(2), .text("2"), .bool(true)]
        for value in wrongKinds {
            var record = Self.stop.record
            record.fields[CrewFormat.field] = value
            #expect(throws: CrewDecodeError.self) {
                try CrewStop(record: record)
            }
        }
    }

    @Test func aMissingIDIsRefused() {
        var record = Self.stop.record
        record.fields["stopID"] = nil
        #expect(throws: CrewDecodeError.missingField("stopID")) {
            try CrewStop(record: record)
        }
    }

    @Test func anUnknownOutcomeIsRefusedNotGuessed() {
        var record = Self.report.record
        record.fields["outcome"] = .text("halfDone")
        #expect(throws: CrewDecodeError.unknownValue(field: "outcome", value: "halfDone")) {
            try CrewStopReport(record: record)
        }
    }

    @Test func aRecordOfAnotherTypeIsRefused() {
        let record = Self.route.record
        #expect(throws: CrewDecodeError.wrongType("CrewRoute")) {
            try CrewStop(record: record)
        }
    }
}

/// Crew sharing's rules in `Access`, `ProGate` and `UserRole`.
struct CrewAccessTests {
    @Test func sharingWithCrewIsPro() {
        #expect(Access(plan: .pro, clientCount: 50).canShareWithCrew)
        #expect(Access(plan: .pro, clientCount: 2, paymentIssue: true).canShareWithCrew)
        #expect(Access(plan: .free, clientCount: 2).canShareWithCrew == false)
        #expect(Access(plan: .lapsed, clientCount: 2).canShareWithCrew == false)
        #expect(Access(plan: .lapsed, clientCount: 50).canShareWithCrew == false)
    }

    @Test func aBusinessHasUpToFiveCrew() {
        let pro = Access(plan: .pro, clientCount: 3)
        #expect(Access.crewLimit == 5)
        #expect(pro.canAddCrewMember(memberCount: 0))
        #expect(pro.canAddCrewMember(memberCount: 4))
        #expect(pro.canAddCrewMember(memberCount: 5) == false)
        #expect(pro.canAddCrewMember(memberCount: 9) == false)
        #expect(Access(plan: .free, clientCount: 3).canAddCrewMember(memberCount: 0) == false)
    }

    @Test func invitingCrewNeedsPro() {
        let pro = Access(plan: .pro, clientCount: 3)
        #expect(ProGate.inviteCrew(pro) == nil)
        #expect(ProGate.inviteCrew(Access(plan: .free, clientCount: 3)) == .proFeature("Crew sharing"))
        #expect(ProGate.inviteCrew(Access(plan: .lapsed, clientCount: 3)) == .proFeature("Crew sharing"))
        #expect(ProGate.inviteCrew(Access(plan: .lapsed, clientCount: 50)) == .readOnly)
    }

    @Test func onlyACrewDeviceHidesMoney() {
        #expect(Access(plan: .pro, clientCount: 3).seesMoney)
        #expect(Access(plan: .free, clientCount: 3).seesMoney)
        #expect(Access(plan: .lapsed, clientCount: 50).seesMoney)
        #expect(Access(plan: .pro, clientCount: 0, isCrewDevice: true).seesMoney == false)
    }

    @Test func theCrewRoleIsItsOwnValue() {
        #expect(UserRole.crew == "crew")
        #expect(UserRole.business == "operator")
        #expect(UserRole.resolved(UserRole.crew) == UserRole.crew)
    }
}
