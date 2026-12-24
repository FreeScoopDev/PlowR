#if DEBUG
import Foundation
import SwiftData
import UIKit

/// A sample business for screenshots and checking screens by eye, from the
/// command line with no taps: launched with `-PlowRDemo YES`, PlowR signs in
/// as the dev user, skips the role screen and, the first time, fills the store
/// with clients, a route, today's visits and invoices in every state.
/// `-PlowRDemoTab 2` opens a tab (0 Home … 4 Schedule); `-PlowRDemoRoute YES`
/// starts the sample route; `-PlowRDemoPro YES` shows PlowR Pro. Debug builds only.
/// `-PlowRDemoOffline YES` keeps the launch off iCloud, with a store in memory
/// (`isOffline`): what the UI tests add. `-PlowRDemoKeepStore YES` makes that
/// store a file that lasts between launches (`keptStoreURL`).
///
///     xcrun simctl launch <device> Scoops.PlowR -PlowRDemo YES -PlowRDemoTab 1
enum DemoLaunch {
    static let operatorID = "dev-user"

    /// The sample clients (`SampleData.clients`): the demo business's, and
    /// what Settings → Developer → Populate Sample Clients adds.
    static var sampleClients: [(name: String, phone: String, address: String, lat: Double, lon: Double)] {
        SampleData.clients
    }

    /// `-PlowRDemoPro YES` (with `-PlowRDemo YES`): the plan reads as PlowR Pro,
    /// for screenshots of the Pro screens (see `Subscription.shared`).
    static var isPro: Bool { isOn && UserDefaults.standard.bool(forKey: "PlowRDemoPro") }
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "PlowRDemo") }
    /// `-PlowRDemoOffline YES` (`PlowRApp.isOfflineDemo`): iCloud, the App
    /// Store, WeatherKit and the calendar are never opened or asked by the
    /// launch itself (the paywall, Restore Purchases and Manage Subscription
    /// still ask StoreKit when tapped), the plan
    /// is free (Pro with `-PlowRDemoPro YES`), and the store is in memory,
    /// new at every launch. So a UI test starts from the same business each
    /// time, and an unsigned build (no iCloud entitlement, as
    /// `scripts/test.sh` builds) doesn't trap. Nothing the launch adds is kept.
    nonisolated static var isOffline: Bool { UserDefaults.standard.bool(forKey: "PlowRDemoOffline") }
    /// `-PlowRDemoKeepStore YES` (with `-PlowRDemoOffline YES`): the offline
    /// store is a file instead, in a folder of its own beside nothing else
    /// (`keptStoreFolder`, never the app's real store), still with iCloud
    /// said off, so what one launch did is there at the next: the QA
    /// pre-pass ends the app mid-route and opens it again
    /// (`docs/qa-prepass.md`). `-PlowRDemoWipeStore YES` on the same launch
    /// removes that folder first, so a check starts from a new store; a launch
    /// without it opens what the last one left.
    nonisolated static var keptStoreURL: URL? {
        guard isOffline, UserDefaults.standard.bool(forKey: "PlowRDemoKeepStore") else { return nil }
        let folder = keptStoreFolder
        if UserDefaults.standard.bool(forKey: "PlowRDemoWipeStore"), !wipedThisLaunch {
            // Once a launch: Try Again (a store that wouldn't open) asks again.
            wipedThisLaunch = true
            try? FileManager.default.removeItem(at: folder)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("demo.store")
    }
    nonisolated static var keptStoreFolder: URL {
        URL.applicationSupportDirectory.appendingPathComponent("PlowRDemoStore", isDirectory: true)
    }
    nonisolated(unsafe) private static var wipedThisLaunch = false
    /// `-PlowRDemoNoSeed YES` (with `-PlowRDemo YES`): signed in as the dev
    /// user, but the sample business is not added. For looking at a kept
    /// store as it is: after Delete Account & Data it must hold nothing.
    static var skipsSeed: Bool { UserDefaults.standard.bool(forKey: "PlowRDemoNoSeed") }
    /// `-PlowRDemoQA YES` (with `-PlowRDemo YES`): the sample business gets a
    /// few more records when it's made (`seedQARecords`), which the QA
    /// pre-pass's checks of Send Reminders, photo labels and the Service
    /// Report read (`docs/qa-prepass.md`). Not in the plain demo: the App
    /// Store and help screenshots show that one as it is.
    static var addsQARecords: Bool { isOn && UserDefaults.standard.bool(forKey: "PlowRDemoQA") }
    /// `-PlowRDemoCanText YES` (with `-PlowRDemo YES`): the route screen's
    /// offers to text a client show in a simulator, which can't text
    /// (`MessageComposer.canSendText`). For looking at them only: Send Message
    /// opens Messages, which isn't there.
    static var saysCanText: Bool { isOn && UserDefaults.standard.bool(forKey: "PlowRDemoCanText") }
    /// `-PlowRDemoImport YES` (with `-PlowRDemo YES`): what Choose a CSV File
    /// (Import from Spreadsheet) loads instead of opening the system's file
    /// picker: a made-up client list, written to the temporary folder. Four
    /// new clients, and one the sample business already has.
    static func importFile() -> URL? {
        guard isOn, UserDefaults.standard.bool(forKey: "PlowRDemoImport") else { return nil }
        let known = SampleData.clients[0]
        let rows = [
            ("Jordan Avery", "603-555-0141", "jordan@example.com", "40 Hemlock Rise, Claremont, NH 03743"),
            ("Priya Nolan", "603-555-0142", "priya@example.com", "9 Quarry Bend, Claremont, NH 03743"),
            ("Casey Whitlock", "603-555-0143", "casey@example.com", "118 Tamarack St, Claremont, NH 03743"),
            ("Lee Sandoval", "603-555-0144", "lee@example.com", "26 Foxglove Ter, Claremont, NH 03743"),
            (known.name, known.phone, "dana@example.com", known.address)
        ]
        let csv = "Name,Phone,Email,Address\n"
            + rows.map { "\($0.0),\($0.1),\($0.2),\"\($0.3)\"\n" }.joined()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Client List.csv")
        do { try csv.write(to: file, atomically: true, encoding: .utf8) } catch { return nil }
        return file
    }
    /// `-PlowRDemoDeleteWait 5` (with `-PlowRDemoOffline YES`): Delete
    /// Everything waits as if for iCloud, which confirms after that many
    /// seconds. An offline launch has no iCloud, so without this it never
    /// waits, and the wait is where the screens must not read the deleted
    /// records (AccountErase). For `DeleteEverythingTests`.
    @MainActor
    static var deleteWait: ICloudDeleteWait? {
        let seconds = UserDefaults.standard.double(forKey: "PlowRDemoDeleteWait")
        guard isOffline, seconds > 0 else { return nil }
        let begin = Date()
        return ICloudDeleteWait(uploads: {
            let now = Date()
            guard now.timeIntervalSince(begin) >= seconds else { return SyncHealth.Uploads() }
            return SyncHealth.Uploads(ended: [SyncEvent(kind: .exporting, started: now, ended: now, succeeded: true)])
        })
    }
    /// `-PlowRDemoNew YES`: a brand-new business instead (its own user, no
    /// data, setup not done), to see first-run setup.
    static var isNew: Bool { UserDefaults.standard.bool(forKey: "PlowRDemoNew") }
    /// A fresh business each launch, so setup shows every time.
    static let newOperatorID = "dev-new-\(Int(Date().timeIntervalSince1970))"
    static var tab: Int? {
        UserDefaults.standard.object(forKey: "PlowRDemoTab") == nil ? nil : UserDefaults.standard.integer(forKey: "PlowRDemoTab")
    }

    @MainActor
    static func prepare(auth: AuthManager, context: ModelContext) {
        if isNew {
            UserDefaults.standard.set(UserRole.business, forKey: UserRole.key)
            UserDefaults.standard.removeObject(forKey: FirstRun.completedKey(newOperatorID))
            UserDefaults.standard.removeObject(forKey: FirstRun.checklistHiddenKey(newOperatorID))
            if auth.userID != newOperatorID { auth.signIn(userID: newOperatorID, fullName: nil) }
            return
        }
        guard isOn else { return }
        // A helper's sample state on a phone with no business of its own.
        if let helper = CrewHelperDemo.current, !helper.signsIn {
            if auth.isSignedIn { auth.signOut() }
            return
        }
        if (UserDefaults.standard.string(forKey: UserRole.key) ?? "").isEmpty {
            UserDefaults.standard.set(UserRole.business, forKey: UserRole.key)
        }
        if !auth.isSignedIn { auth.signIn(userID: operatorID, fullName: nil) }
        // Only ever for the dev user: a real account signed in on a debug
        // build (whose data syncs to iCloud) gets nothing added.
        guard auth.userID == operatorID else { return }
        let mine = FetchDescriptor<Client>(predicate: #Predicate { $0.operatorID == "dev-user" })
        if !skipsSeed, ((try? context.fetchCount(mine)) ?? 0) == 0 {
            seed(in: context, now: .now)
            if addsQARecords { seedQARecords(in: context, now: .now) }
        }
        CrewDemo.sampleWork(in: context)
        // `-PlowRDemoRoute YES`: the sample route running, for the route
        // screen, Live Activity and widget.
        if UserDefaults.standard.bool(forKey: "PlowRDemoRoute"), !ActiveRouteStore.shared.isActive,
           let route = (try? context.fetch(FetchDescriptor<PlowRoute>()))?.first(where: { $0.operatorID == operatorID }) {
            ActiveRouteStore.shared.start(route)
        }
    }

    @MainActor
    static func seed(in context: ModelContext, now: Date) {
        let profile = BusinessProfile(operatorID: operatorID)
        profile.companyName = "Summit Ridge Grounds"
        profile.tagline = "Snow · Lawn · Landscaping"
        profile.address = "PO Box 120\nSummit Ridge"   // invented, for screenshots
        profile.phone = "603-555-0100"                  // the Request Link needs one
        profile.defaultTaxRate = 6
        context.insert(profile)
        ServiceCatalog.addStandard(ServiceCatalog.standardCategories[0], operatorID: operatorID, existing: [], to: context)

        // The same records Explore with Sample Data adds (SampleData), not
        // tagged Sample, with the demo's own lines and figures (6% tax), which
        // the App Store screenshots show.
        let line: (String, Double) -> [SampleData.Line] = { [SampleData.Line(name: $0, price: $1, serviceID: "")] }
        SampleData.seed(in: context, operatorID: operatorID, now: now, lines: [
            SampleData.Line(name: "Plow driveway", price: 60, serviceID: "demo-0"),
            SampleData.Line(name: "Salt walkway", price: 25, serviceID: "demo-1")
        ], documents: SampleData.Documents(overdue: line("Plow driveway", 240), owed: line("Plow driveway", 180),
                                           paid: line("Plow driveway", 320), draft: line("Plow driveway", 95),
                                           quote: line("Seasonal plowing", 1_200), taxRate: 6, keyPrefix: "demo"),
           tag: nil)
        try? context.save()
    }

    /// What `-PlowRDemoQA YES` adds to the sample business, for the QA
    /// pre-pass (the figures are in `QAPrepassTests`):
    /// - Marcus Hale: a second overdue invoice ($127.20, due 40 days ago), so
    ///   one client has two, and one not yet due ($42.40), which a reminder's
    ///   total leaves out; Tom Brewer: one overdue ($95.40, due 5 days ago).
    /// - Dana Whitfield: a Before and an After photo with no label and an
    ///   After photo labelled Ice; jobs 19, 21, 29, 30 and 60 days back, on
    ///   each side of where the report's periods begin; and a signed contract
    ///   that began 20 days ago and is still running, covering their address.
    @MainActor
    static func seedQARecords(in context: ModelContext, now: Date) {
        let calendar = Calendar.current
        let day: (Int) -> Date = { calendar.date(byAdding: .day, value: $0, to: now) ?? now }
        let mine = (try? context.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.operatorID == "dev-user" }))) ?? []
        func client(_ index: Int) -> Client? { mine.first { $0.name == SampleData.clients[index].name } }

        func sentInvoice(_ client: Client, _ price: Double, sent: Int, due: Int) {
            let item = ProposalLineItem(serviceName: "Plow driveway", zoneLabel: "", quantity: 1, unitType: "flat",
                                        unitPrice: price, sortOrder: 0)
            context.insert(item)
            let invoice = Proposal(operatorID: operatorID, client: client)
            invoice.invoiceNumber = InvoiceNumbering.next(operatorID: operatorID, in: context)
            invoice.createdAt = day(sent)
            invoice.taxRate = 6
            invoice.lineItems = [item]
            invoice.invoiceSentAt = day(sent)
            invoice.invoiceDueDate = day(due)
            context.insert(invoice)
        }
        if let marcus = client(1) {
            sentInvoice(marcus, 120, sent: -70, due: -40)
            sentInvoice(marcus, 40, sent: -2, due: 28)
        }
        if let tom = client(4) { sentInvoice(tom, 90, sent: -35, due: -5) }

        if let dana = client(0) {
            let photos: [(isBefore: Bool, color: UIColor, label: String)] = [
                (true, .systemGray, ""), (false, .systemTeal, ""), (false, .systemIndigo, PhotoLabel.ice.rawValue)]
            for (isBefore, color, label) in photos {
                let size = CGSize(width: 640, height: 480)
                let image = UIGraphicsImageRenderer(size: size).image { drawing in
                    color.setFill()
                    drawing.fill(CGRect(origin: .zero, size: size))
                }
                guard let data = image.jpegData(compressionQuality: 0.8) else { continue }
                let photo = StopPhoto(operatorID: operatorID, clientID: dana.id.uuidString, routeID: "",
                                      isBefore: isBefore, imageData: data)
                photo.caption = label
                context.insert(photo)
            }

            for back in [19, 21, 29, 30, 60] {
                let job = ServiceRecord(operatorID: operatorID, sourceKey: "demo-qa:\(dana.id.uuidString):\(back)", source: .route)
                job.clientID = dana.id.uuidString
                job.propertyID = dana.id.uuidString
                job.clientName = dana.name
                job.propertyAddress = dana.address
                let start = calendar.date(bySettingHour: 8, minute: 10, second: 0, of: day(-back)) ?? day(-back)
                job.startedAt = start
                job.arrivedAt = start
                job.performedAt = start.addingTimeInterval(30 * 60)
                job.leftAt = job.performedAt
                job.minutes = 30
                job.lines = [ServiceRecord.Line(serviceID: "demo-0", name: "Plow driveway", unitType: "flat", price: 60)]
                context.insert(job)
            }

            let contract = Contract(name: qaContractName, startDate: day(-20), endDate: day(100), operatorID: operatorID)
            contract.clientID = dana.id.uuidString
            contract.clientName = dana.name
            contract.placeIDs = [dana.id.uuidString]
            contract.signedAt = day(-21)
            context.insert(contract)
            contract.client = dana
        }
        try? context.save()
    }

    /// The running contract `seedQARecords` gives Dana Whitfield.
    static let qaContractName = "Season Plowing"
}
#endif
