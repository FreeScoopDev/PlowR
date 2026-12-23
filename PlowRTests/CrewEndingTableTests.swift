import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Every way a helper's run, or their crew, ends from outside its own screen,
/// crossed with everything Record Job may hold: what was entered is still on
/// the phone, or a message names it.
@MainActor
struct CrewEndingTableTests {
    typealias Phone = CrewHelperSendTests.Phone
    typealias Sync = CrewHelperSyncTests

    enum Ending: CaseIterable {
        case removed, removedAfterSigningOut, leaving, deleting, sameAccountBack, otherAccount, signedOut
        case goneAtRelaunch, goneWithNoScreen, doneFromSiri, doneFromControlCenter, newRun, reopenedInBusinessMode
        case removedInBusinessMode
    }

    enum Holding: CaseIterable {
        case nothing, typed, typedPhotos, saved, savedPhotos, savedThenTyped, missed, photoLoading, reason, sentWithPhoto, whoPending
    }

    static let zone = Sync.zone

    /// The stop everything is entered at, but for `sentWithPhoto`'s.
    static let place = "Lot 1"

    private func openJob(_ phone: Phone, _ store: ActiveRouteStore) throws -> CrewJobAtStop {
        let job = CrewJobAtStop(at: try #require(store.currentStop), run: store.runID, catalog: [], outbox: phone.outbox)
        phone.outbox.openJob = job
        return job
    }

    /// A route with its first stop done, and `holding` at the second.
    private func prepare(_ phone: Phone, _ holding: Holding) async throws -> ActiveRouteStore {
        let store = try phone.startRoute()
        if holding == .sentWithPhoto {
            let job = try openJob(phone, store)
            job.form.addPhotos(1)
            #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: phone.outbox) == .saved)
            phone.outbox.openJob = nil
        }
        store.completeShownStop()
        #expect(store.currentStop?.clientName == Self.place)
        func save(_ change: (inout CrewJobForm) -> Void) throws {
            let job = try openJob(phone, store)
            change(&job.form)
            #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: phone.outbox) == .saved)
            phone.outbox.openJob = nil
        }
        switch holding {
        case .nothing: break
        case .typed: try openJob(phone, store).form.newItem = "Raked"
        case .typedPhotos: try openJob(phone, store).form.addPhotos(2)
        case .photoLoading: try openJob(phone, store).form.expectPhotos(1)
        case .saved: try save { $0.newItem = "Raked" }
        case .savedPhotos: try save { $0.addPhotos(2) }
        case .savedThenTyped:
            try save { $0.newItem = "Raked" }
            try openJob(phone, store).form.addPhotos(1)
        case .missed:
            // The stop is done, comes back by Undo, and what was typed for
            // it meanwhile came too late.
            let job = try openJob(phone, store)
            phone.outbox.openJob = nil
            job.form.newItem = "Raked"
            store.completeShownStop()
            #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: phone.outbox) == .stopDone)
        case .reason:
            let stop = try #require(store.currentStop)
            let open = CrewReasonAtStop(stopID: stop.id, run: store.runID, clientName: stop.clientName)
            open.draft = CantService.Draft(stopID: stop.id, preset: CantService.presets[0], note: "Locked")
            phone.outbox.openReason = open
        case .sentWithPhoto:
            phone.outbox.releaseHeld()
            let entry = try #require(phone.outbox.entries().first { $0.report != nil })
            try phone.outbox.confirm(entry.record.record, systemFields: Data([1]), as: entry.writer)
            #expect(phone.outbox.entry(named: entry.name)?.state == .sent)
        case .whoPending:
            phone.engine.identity = nil
            phone.sync.received(Sync.invite())
            #expect(await phone.sync.join() == .joined)
            await phone.sync.refresh()
            #expect(phone.sync.membership?.asksWhoThisIs == true)
            store.completeShownStop()
        }
        return store
    }

    private func removeRoute(_ context: ModelContext) throws {
        for route in try context.fetch(FetchDescriptor<PlowRoute>()) where route.name == "Monday" { context.delete(route) }
        try context.save()
    }

    private func removedByTheOwner(_ phone: Phone) async {
        phone.engine.look = .notThere
        phone.engine.handler?.handle(.zoneDeleted(Self.zone))
        await CrewHelperSendTests.until("ended") { phone.sync.membership == nil }
    }

    /// Everything the app says after it, each as it would be read.
    private func said(_ phone: Phone) -> [String] {
        let sync = phone.sync
        var pending: [String] = []
        if case .endingPending(let ending, let isFull) = sync.status {
            pending = [CrewEndingCopy.pendingTitle(ending), CrewEndingCopy.pendingText(isFull: isFull)]
        }
        return pending + (sync.ending.map { [CrewEndingCopy.title($0), CrewEndingCopy.text($0)] } ?? []) + sync.outbox.lost.map { "\($0.title) \($0.text)" }
            + sync.unsent.flatMap { [CrewUnsentCopy.title($0), CrewUnsentCopy.text($0), sync.summary(of: $0).text] }
    }

    /// What was entered is on the phone still, where it can go on from.
    private func isKept(_ phone: Phone, _ holding: Holding) -> Bool {
        let outbox = phone.outbox
        let hasRun = phone.sync.routeStore.savedRunID != nil
        let draft = outbox.files.readDrafts().values.first { $0.clientName == Self.place }
        let report = outbox.entries().compactMap(\.report).first { $0.clientName == Self.place }
        let photos = outbox.entries().compactMap(\.photo).filter { $0.reportID == report?.recordName }.count
        switch holding {
        case .nothing: return true
        case .typed, .saved:
            return (hasRun && draft?.customItemNames == ["Raked"]) || report?.customItemNames == ["Raked"]
        case .typedPhotos, .savedPhotos: return (hasRun && draft?.photos.count == 2) || photos == 2
        case .savedThenTyped:
            return (hasRun && draft?.customItemNames == ["Raked"] && draft?.photos.count == 1)
                || (report?.customItemNames == ["Raked"] && photos == 1)
        case .missed: return hasRun && draft?.isMissed == true
        case .photoLoading: return (hasRun && draft?.missedPhotos == 1) || outbox.openJob?.newPhotoCount == 1
        case .reason: return outbox.openReason?.isEntered == true
        case .sentWithPhoto:
            return outbox.entries().contains { $0.photo != nil && !$0.isConfirmed } && outbox.entries().contains { $0.report != nil }
        case .whoPending: return report != nil
        }
    }

    @Test(arguments: Ending.allCases, Holding.allCases)
    func whatIsLostIsNamedOrStillHere(_ ending: Ending, _ holding: Holding) async throws {
        let phone = try await Phone.readingStops()
        defer { phone.finish() }
        let store = try await prepare(phone, holding)
        var texts: [String] = []
        var isDeleted = false
        let notSent = phone.outbox.entries().filter { $0.report != nil && !$0.isConfirmed }.count

        switch ending {
        case .removed: await removedByTheOwner(phone)
        case .removedAfterSigningOut:
            phone.engine.identity = nil
            phone.engine.handler?.handle(.signedOut)
            texts += said(phone)
            phone.engine.look = .notThere
            await phone.sync.refresh()
            #expect(phone.sync.membership == nil)
        case .leaving:
            let before = isKept(phone, holding)
            #expect(await phone.sync.leave() == .routeRunning)
            #expect(isKept(phone, holding) == before && store.isActive)
            // Leaving comes after End Route, whose recap says it.
            phone.outbox.openJob.map { _ in texts.append(CrewRecap(store, outbox: phone.outbox)?.lost ?? "") }
            texts.append(CrewRecap(store, outbox: phone.outbox)?.lost ?? "")
            store.end()
            texts += said(phone)
            guard case .jobsWaiting(let left) = await phone.sync.leave() else { return #expect(Bool(false), "asked") }
            // Sent, with a photo that isn't: Leave names it before it goes.
            #expect(CrewUnsentCopy.leaveText(left).contains("1 photo at Lot 0 hasn't been sent.") == (holding == .sentWithPhoto))
            #expect(await phone.sync.leave(leavingJobs: true) == .left)
        case .deleting:
            texts += CrewSettingsCopy.deleteLines(company: "Pat", businessSignedIn: false, risk: phone.sync.workAtRisk)
            #expect(texts.joined().contains("Deleting removes"))
            #expect(await phone.sync.leaveAndDelete() == .done)
            #expect(!FileManager.default.fileExists(atPath: phone.outbox.files.root.path))
            isDeleted = true
        case .sameAccountBack, .otherAccount, .signedOut:
            phone.engine.identity = nil
            phone.engine.handler?.handle(ending == .signedOut ? .signedOut : .switchedAccounts)
            #expect(phone.outbox.openJob == nil && phone.outbox.openReason == nil)
            await phone.sync.refresh()
            if ending != .signedOut {
                phone.engine.identity = CrewHelperIdentity(memberID: ending == .otherAccount ? "_you" : "_me", memberName: "Robin")
                await phone.sync.refresh()
            }
            #expect(try ending == .signedOut || phone.store.isActive == (ending == .sameAccountBack))
        case .goneAtRelaunch:
            phone.sync.outbox.openJob = nil
            phone.sync.outbox.openReason = nil
            try removeRoute(try #require(phone.sync.container?.mainContext))
            phone.engine.fetches = []
            await phone.relaunch()
            #expect(try !phone.store.hasRun)
        case .goneWithNoScreen:
            try removeRoute(try #require(phone.sync.container?.mainContext))
            store.validate()
            // Nobody saw it: PlowR is ended, and opened again.
            await phone.relaunch()
            phone.sync.outbox.loadLost()
        case .doneFromSiri: #expect(CompleteStopAction.siri(in: store, role: UserRole.crew).completed)
        case .doneFromControlCenter:
            let stop = try #require(store.currentStopID)
            phone.harness.now += 10
            #expect(CompleteStopAction.controlCenter(stopID: stop, in: store, role: UserRole.crew) == nil)
        case .newRun:
            texts.append(CrewRecap(store, outbox: phone.outbox)?.lost ?? "")
            store.end()
            try phone.startRoute()
            #expect(phone.outbox.openJob == nil && phone.outbox.openReason == nil)
        case .reopenedInBusinessMode, .removedInBusinessMode:
            phone.sync.switchWillTurnOff()
            texts += said(phone)
            let business = ActiveRouteStore(defaults: phone.harness.defaults, surfaces: FakeRouteSurfaces())
            var role = UserRole.business
            let surfaces = phone.surfaces
            // The store can be asked once more after the phone is gone, so it holds neither.
            phone.harness.makeRouteStore = { [weak phone] in
                ActiveRouteStore(defaults: $1, surfaces: surfaces, sites: FakeSiteWatching(), recorder: $0, keys: .crew, stores: {
                    RouteStores(business: business, crew: { phone?.sync.openRouteStore }, role: { role })
                }, savesAtStart: true, now: { phone?.harness.now ?? .distantPast })
            }
            await phone.relaunch()
            #expect(try !phone.store.isActive && phone.store.hasRun)
            #expect(isKept(phone, holding) || texts.joined().contains(Self.place))
            if ending == .removedInBusinessMode {
                phone.harness.defaults.set(role, forKey: UserRole.key)
                await removedByTheOwner(phone)
                #expect(phone.harness.defaults.string(forKey: UserRole.key) == UserRole.business)
                #expect(phone.sync.ending != nil && phone.sync.routeStore.savedRunID == nil)
                break
            }
            role = UserRole.crew
            phone.sync.routesShown()
            #expect(try phone.store.isActive)
        }
        texts += said(phone)

        // The first job done is there to be sent, or asked about.
        let jobs = CrewRunCopy.jobs(notSent)
        let isCounted = notSent > 0 && texts.contains { text in
            ["didn't reach ", "recorded earlier \(notSent == 1 ? "is" : "are") still on this phone", "you recorded haven't reached ",
             "you recorded hasn't reached ", "recorded on this phone haven't reached ", "recorded on this phone hasn't reached "]
                .contains { text.contains("\(jobs) \($0)") }
        }
        // They can't go from here any more: that is said, with how many.
        if phone.sync.membership == nil || ending == .otherAccount { #expect(isCounted == (notSent > 0), "\(texts)") }
        let isPhotoNamed = texts.contains { $0.contains("1 photo at Lot 0") }
        #expect(isPhotoNamed || (isDeleted ? isCounted : phone.outbox.entries().contains { $0.report != nil }))
        // A sent job goes with the crew, and its photo with it.
        if holding == .sentWithPhoto, phone.sync.membership == nil { #expect(isPhotoNamed && !isKept(phone, holding)) }
        if holding == .nothing {
            #expect(!texts.contains { $0.contains("won't be sent") }, "\(texts)")
        } else if ending == .goneAtRelaunch, [.typed, .typedPhotos, .photoLoading, .reason].contains(holding) {
            // On a screen of a PlowR that was ended: never on the phone.
        } else {
            let photos: [Holding: String] = [.typedPhotos: "Lot 1 (2 photos)", .savedPhotos: "Lot 1 (2 photos)",
                                             // The photo was on a screen of a PlowR that was ended.
                                             .savedThenTyped: ending == .goneAtRelaunch ? "Lot 1" : "Lot 1 (1 photo)", .photoLoading: "Lot 1 (1 photo)"]
            let isNamed: Bool = switch holding {
            case .sentWithPhoto: isPhotoNamed
            case .whoPending: isCounted
            default: texts.contains { $0.contains(photos[holding] ?? Self.place) && $0.contains("won't be sent") }
            }
            #expect(isNamed || isKept(phone, holding), "\(ending) \(holding): \(texts)")
        }
        for text in texts {
            #expect(!text.contains("Mike") && !text.contains("Robin"))
            // Whoever reads it isn't, or may not be, who entered it.
            if ending == .otherAccount || ending == .signedOut {
                #expect(text.range(of: #"\byou(r|'re)?\b"#, options: [.regularExpression, .caseInsensitive]) == nil, "\(text)")
            }
            if ending == .removedAfterSigningOut || (holding == .whoPending && phone.sync.membership == nil) {
                for claim in ["you entered", "you recorded", "You came off"] { #expect(!text.contains(claim), "\(text)") }
            }
        }
    }

    // MARK: On a full phone

    enum FullEnding: CaseIterable {
        case removed, leaving, otherAccount, signedOut
        /// The crew's end, and then another Apple Account.
        case removedThenOtherAccount, leavingThenOtherAccount

        var isLeaving: Bool { self == .leaving || self == .leavingThenOtherAccount }
        var isTheCrewsEnd: Bool { self != .otherAccount && self != .signedOut }
        /// Whoever reads it isn't, or may not be, who was on the crew.
        var isReadByAnother: Bool { self != .removed && self != .leaving }
    }

    /// Of the crew or its work: what the reader can do now is theirs.
    private static func saysYou(_ text: String) -> Bool {
        text.replacingOccurrences(of: "You can share a summary", with: "").range(of: #"\byou(r|'re)?\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The copy as it stands: shut, its routes never listed.
    private func expectShut(_ phone: Phone, _ when: String) {
        let sync = phone.sync
        #expect(sync.container == nil && sync.openRouteStore == nil && !phone.engine.isRunning, "\(when)")
        #expect(phone.harness.files.hasStore, "\(when): it couldn't go")
        let screen = CrewRoutesScreen.make(status: sync.status, routeCount: 2, crewActive: true, storeOpen: sync.container != nil)
        #expect(screen.main != .routes && screen.main != .empty && screen.topLines(company: "Pat").isEmpty, "\(when): \(sync.status)")
    }

    /// No room to write anything as the crew ends, or the Apple Account goes:
    /// the copy stays shut, PlowR opened again or not, and once there is room
    /// it goes, with everything entered named or still here.
    @Test(arguments: FullEnding.allCases, Holding.allCases)
    func aFullPhoneKeepsTheCopyShutAndNamesEverything(_ ending: FullEnding, _ holding: Holding) async throws {
        let phone = try await Phone.readingStops()
        defer { phone.finish() }
        let store = try await prepare(phone, holding)
        let company = try #require(phone.sync.membership?.companyName)
        let context = try #require(phone.sync.container?.mainContext)
        for route in try context.fetch(FetchDescriptor<PlowRoute>()) where route.name != "Monday" { route.name = "The first person's" }
        try context.save()
        var texts: [String] = []
        if ending.isLeaving {
            texts.append(CrewRecap(store, outbox: phone.outbox)?.lost ?? "")
            store.end()
            phone.outbox.lostWasSaid()
        }
        // The recap was still the first person's to read.
        let saidBefore = texts.count
        let isTheCrewsEnd = ending.isTheCrewsEnd

        phone.isFull = true
        switch ending {
        case .removed, .removedThenOtherAccount:
            phone.engine.look = .notThere
            phone.engine.handler?.handle(.zoneDeleted(Self.zone))
            await CrewHelperSendTests.until("tried") { phone.sync.container == nil }
        case .leaving, .leavingThenOtherAccount: #expect(await phone.sync.leave(leavingJobs: true) == .couldNotRemove)
        case .otherAccount, .signedOut:
            phone.engine.identity = nil
            phone.engine.handler?.handle(ending == .signedOut ? .signedOut : .switchedAccounts)
            phone.engine.identity = ending == .signedOut ? nil : CrewHelperIdentity(memberID: "_you", memberName: "Robin")
        }
        if isTheCrewsEnd, ending.isReadByAnother {
            phone.engine.identity = CrewHelperIdentity(memberID: "_you", memberName: "Robin")
            phone.harness.notices.post(name: .CKAccountChanged, object: nil)
            await CrewHelperSendTests.until("marked") { phone.sync.membership?.memberID.isEmpty == true }
        }
        for when in ["at once", "after a refresh", "after a relaunch", "after another"] {
            if when == "after a refresh" { await phone.sync.refresh() }
            if when.contains("relaunch") || when == "after another" { await phone.relaunch() }
            expectShut(phone, when)
            texts += said(phone)
            guard isTheCrewsEnd else { continue }
            let reason: CrewEnding.Reason = ending.isLeaving ? .left : .ended
            let over = CrewEnding(companyName: company, reason: reason, mayBeAnothers: ending.isReadByAnother)
            #expect(phone.sync.status == .endingPending(over, isFull: true), "\(when)")
            if ending.isReadByAnother {
                let lines = CrewSettingsCopy.deleteLines(company: company, businessSignedIn: false, risk: phone.sync.workAtRisk,
                                                         hasSent: phone.sync.hasSentJobs, isOver: phone.sync.activeMembership == nil)
                for text in texts.dropFirst(saidBefore) + lines { #expect(!Self.saysYou(text), "\(when): \(text)") }
            }
            #expect(phone.sync.ending == nil && phone.harness.files.readEnding() == nil)
            #expect(phone.sync.unsent.allSatisfy { $0.companyName == company }, "asked about in full")
        }
        for text in texts {
            #expect(!text.contains("off this phone"), "\(text)")
            // Off the crew, nothing here will be.
            if isTheCrewsEnd { #expect(!text.contains("will be sent"), "\(text)") }
        }
        #expect(phone.harness.files.readMembership().membership?.hasSentJobs != nil)

        phone.isFull = false
        await phone.relaunch()
        texts += said(phone)
        if isTheCrewsEnd {
            #expect(phone.sync.membership == nil && !phone.harness.files.hasStore)
            #expect(phone.sync.ending?.reason == (ending.isLeaving ? .left : .ended))
            if ending.isReadByAnother {
                let over = try #require(phone.sync.ending)
                #expect(CrewEndingCopy.title(over) == "This phone is no longer on \(company)'s crew")
                #expect(CrewEndingCopy.text(over).hasPrefix("Their routes are off this phone."))
            }
            phone.sync.dismissEnding()
            await phone.relaunch()
            #expect(phone.sync.ending == nil && phone.sync.status == .notAMember, "said once")
        } else {
            #expect(!phone.harness.files.isMembershipSetAside)
            let routes = try phone.sync.container?.mainContext.fetch(FetchDescriptor<PlowRoute>()) ?? []
            #expect(!routes.contains { $0.name == "The first person's" })
        }
        for text in texts.dropFirst(saidBefore) where ending.isReadByAnother {
            #expect(!Self.saysYou(text), "\(text)")
            for claim in ["you entered", "you recorded", "You came off", "you already sent"] { #expect(!text.contains(claim), "\(text)") }
        }
        // The job done first is asked about, or waits for its own person.
        if isTheCrewsEnd || ending == .otherAccount { #expect(texts.contains { $0.contains("Lot 0") }, "\(texts)") }
        guard ![.nothing, .sentWithPhoto, .whoPending].contains(holding), !ending.isLeaving || holding != .reason else { return }
        #expect(isKept(phone, holding) || texts.contains { $0.contains(Self.place) }, "\(ending) \(holding): \(texts)")
    }
}

extension CrewHelperSendTests.Phone {
    /// A phone whose route's three stops ("Lot 0" on) and one service are in
    /// iCloud too, so that they are there again after its copy goes.
    static func readingStops() async throws -> CrewHelperSendTests.Phone {
        typealias Sync = CrewHelperSyncTests
        let phone = try await CrewHelperSendTests.Phone()
        let stops = (0..<3).map {
            CrewStop(stopID: "6B0A3C1E-0000-4000-8000-00000000000\($0)", routeID: Sync.routeID.uuidString, order: $0,
                     clientID: "", propertyID: "", name: "Lot \($0)", phone: "", address: "", latitude: 0, longitude: 0,
                     isCustomStop: true, targetMinutes: 0, stopNotes: "", placeNotes: "", equipmentNotes: "",
                     expectedServiceIDs: []).record
        }
        let service = CrewService(serviceID: "6B0A3C1E-0000-4000-8000-0000000000A0", name: "Mulch", category: "lawn",
                                  unitType: "perUnit", unitLabel: "bags", isActive: true, sortOrder: 0).record
        phone.engine.handler?.handle(Sync.fetched(stops + [service]))
        phone.engine.fetches = [.events([Sync.fetched(stops + [service])] + Sync.fullRead())]
        return phone
    }
}
