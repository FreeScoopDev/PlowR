import Foundation
import SwiftData

/// Every model in `PlowRApp.models`, with every stored property by its
/// Swift name. A property added to a model must be added here too:
/// `BackupCatalogTests` reads the schema and fails on one that's missing.
/// Parents come before their children, so a child's parent is always
/// decided first (restored or skipped) and its copy deleted first by the
/// duplicate sweep.
nonisolated extension Backup {
    static var tables: [any BackupTableKind] {
        [clients, routes, documents, profiles, services, paymentMethods, visits, serviceRecords, texts,
         triggerChecks, missedStops, mileage, expenses, photos,
         stops, zones, properties, contracts, lineItems, payments, credits, sends]
    }

    static func table(named name: String) -> (any BackupTableKind)? {
        tables.first { $0.name == name }
    }

    private static var clients: BackupTable<Client> {
        BackupTable(title: "clients", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("name", \.name), .init("phone", \.phone), .init("address", \.address),
            .init("latitude", \.latitude), .init("longitude", \.longitude), .init("operatorID", \.operatorID),
            .init("createdAt", \.createdAt), .init("totalVisits", \.totalVisits),
            .init("totalServiceMinutes", \.totalServiceMinutes), .init("lastServiceDate", \.lastServiceDate),
            .init("skipNotificationPrompt", \.skipNotificationPrompt), .init("goalMinutes", \.goalMinutes),
            .init("defaultStopNotes", \.defaultStopNotes), .init("preferredPayment", \.preferredPayment),
            .init("isComped", \.isComped), .init("taxExempt", \.taxExempt),
            .init("defaultDiscountPercent", \.defaultDiscountPercent), .init("email", \.email), .init("tags", \.tags),
            .init("notes", \.notes), .init("isActive", \.isActive), .init("lastMessageSentAt", \.lastMessageSentAt),
            .init("clientRespondedAt", \.clientRespondedAt), .init("lostAt", \.lostAt),
            .init("customerSince", \.customerSince), .init("addressNotFoundAt", \.addressNotFoundAt),
            .init("expectedServiceIDs", \.expectedServiceIDs)
        ], rebuilt: ["zones", "properties", "contracts"],
        make: { Client(name: "", phone: "", address: "", operatorID: "") })
    }

    private static var routes: BackupTable<PlowRoute> {
        BackupTable(title: "routes", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("name", \.name), .init("operatorID", \.operatorID), .init("createdAt", \.createdAt),
            .init("sharedWithCrew", \.sharedWithCrew)
        ], rebuilt: ["stops"], make: { PlowRoute(name: "", operatorID: "") })
    }

    private static var documents: BackupTable<Proposal> {
        BackupTable(title: "quotes and invoices", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
            .init("clientName", \.clientName), .init("clientAddress", \.clientAddress),
            .init("clientPhone", \.clientPhone), .init("notes", \.notes), .init("discountAmount", \.discountAmount),
            .init("taxRate", \.taxRate), .init("disclaimer", \.disclaimer), .init("validUntil", \.validUntil),
            .init("createdAt", \.createdAt), .init("invoiceNumber", \.invoiceNumber),
            .init("invoiceDate", \.invoiceDate), .init("invoiceDateSetByHand", \.invoiceDateSetByHand),
            .init("invoiceDueDate", \.invoiceDueDate), .init("invoiceSentAt", \.invoiceSentAt),
            .init("invoicePaidAt", \.invoicePaidAt), .init("revisionOf", \.revisionOf), .init("voidedAt", \.voidedAt),
            .init("voidNote", \.voidNote), .init("visitID", \.visitID), .init("contractID", \.contractID),
            .init("installmentIndex", \.installmentIndex)
        ], rebuilt: ["lineItems", "payments", "creditUses", "sends"], make: {
            let document = Proposal(operatorID: "", client: Client(name: "", phone: "", address: "", operatorID: ""))
            document.clientID = ""
            return document
        })
    }

    private static var profiles: BackupTable<BusinessProfile> {
        BackupTable(title: "business profile", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("companyName", \.companyName),
            .init("phone", \.phone), .init("email", \.email), .init("tagline", \.tagline),
            .init("licenseNumber", \.licenseNumber), .init("taxNumber", \.taxNumber), .init("address", \.address),
            .init("paymentTermsDays", \.paymentTermsDays), .init("defaultDisclaimer", \.defaultDisclaimer),
            .init("defaultTaxRate", \.defaultTaxRate), .init("accentColorHex", \.accentColorHex),
            .init("colorPDFs", \.colorPDFs), .init("compactHeader", \.compactHeader),
            .init("customVisitReasons", \.customVisitReasons), .init("requestServices", \.requestServices),
            .init("requestServicesChosen", \.requestServicesChosen), .init("requestWelcome", \.requestWelcome),
            .init("seasonStartMonth", \.seasonStartMonth)
        ], picture: BackupPicture(name: "logoData", folder: Backup.logoEntry, expected: { $0.logoData != nil },
                                  read: { $0.logoData }, write: { $0.logoData = $1 }, withoutIt: [],
                                  fetch: { _, _ in [] }, streamed: false),
        make: { BusinessProfile(operatorID: "") })
    }

    private static var services: BackupTable<ServiceItem> {
        BackupTable(title: "services", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("name", \.name), .init("category", \.category), .init("unitType", \.unitType),
            .init("pricePerUnit", \.pricePerUnit), .init("unitLabel", \.unitLabel), .init("isActive", \.isActive),
            .init("isBuiltIn", \.isBuiltIn), .init("operatorID", \.operatorID), .init("sortOrder", \.sortOrder)
        ], make: { ServiceItem(name: "", category: "custom", unitType: "flat", pricePerUnit: 0, operatorID: "") })
    }

    private static var paymentMethods: BackupTable<PaymentMethod> {
        BackupTable(title: "payment methods", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("label", \.label), .init("value", \.value),
            .init("methodType", \.methodType), .init("isActive", \.isActive), .init("sortOrder", \.sortOrder)
        ], make: { PaymentMethod(operatorID: "", label: "", value: "", methodType: "link") })
    }

    private static var visits: BackupTable<ScheduledVisit> {
        BackupTable(title: "visits", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
            .init("clientName", \.clientName), .init("clientAddress", \.clientAddress),
            .init("scheduledDate", \.scheduledDate), .init("estimatedMinutes", \.estimatedMinutes),
            .init("statusRaw", \.statusRaw), .init("notes", \.notes), .init("visitReason", \.visitReason),
            .init("expectedServiceIDs", \.expectedServiceIDs), .init("completedAt", \.completedAt),
            .init("proposalID", \.proposalID), .init("isAfterHours", \.isAfterHours),
            .init("afterHoursMultiplier", \.afterHoursMultiplier), .init("externalCalendarID", \.externalCalendarID),
            .init("isRecurring", \.isRecurring), .init("recurrenceTypeRaw", \.recurrenceTypeRaw),
            .init("recurrenceInterval", \.recurrenceInterval), .init("recurrenceWeekdays", \.recurrenceWeekdays),
            .init("recurrenceEndDate", \.recurrenceEndDate), .init("seriesID", \.seriesID),
            .init("serviceLogged", \.serviceLogged), .init("propertyID", \.propertyID)
        ], make: {
            let visit = ScheduledVisit(operatorID: "", clientID: "", clientName: "", clientAddress: "",
                                       scheduledDate: Date())
            visit.seriesID = ""
            return visit
        })
    }

    private static var serviceRecords: BackupTable<ServiceRecord> {
        BackupTable(title: "jobs", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("sourceKey", \.sourceKey),
            .init("sourceRaw", \.sourceRaw), .init("clientID", \.clientID), .init("propertyID", \.propertyID),
            .init("clientName", \.clientName), .init("propertyAddress", \.propertyAddress),
            .init("startedAt", \.startedAt), .init("performedAt", \.performedAt), .init("arrivedAt", \.arrivedAt),
            .init("leftAt", \.leftAt), .init("minutes", \.minutes), .init("servicesData", \.servicesData),
            .init("notes", \.notes), .init("routeID", \.routeID), .init("routeName", \.routeName),
            .init("runID", \.runID), .init("runDay", \.runDay), .init("stopID", \.stopID),
            .init("visitID", \.visitID),
            .init("isBillable", \.isBillable), .init("invoiceID", \.invoiceID), .init("createdAt", \.createdAt),
            .init("performedByID", \.performedByID), .init("performedByName", \.performedByName),
            .init("crewReportID", \.crewReportID), .init("crewReportData", \.crewReportData),
            .init("crewReviewRaw", \.crewReviewRaw)
        ], make: { ServiceRecord(operatorID: "", sourceKey: "", source: .manual) })
    }

    private static var texts: BackupTable<SentText> {
        BackupTable(title: "texts", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
            .init("clientName", \.clientName), .init("sentAt", \.sentAt), .init("kind", \.kind), .init("body", \.body)
        ], make: { SentText(clientID: "", kind: "", body: "", sentAt: Date()) })
    }

    private static var triggerChecks: BackupTable<TriggerCheck> {
        BackupTable(title: "below-trigger days", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
            .init("clientName", \.clientName), .init("placeID", \.placeID), .init("day", \.day),
            .init("checkedAt", \.checkedAt), .init("sourceRaw", \.sourceRaw), .init("runID", \.runID),
            .init("stopID", \.stopID), .init("routeName", \.routeName), .init("arrivedAt", \.arrivedAt),
            .init("note", \.note), .init("createdAt", \.createdAt),
            .init("performedByID", \.performedByID), .init("performedByName", \.performedByName),
            .init("crewReportRevision", \.crewReportRevision)
        ], make: { TriggerCheck(operatorID: "", clientID: "", clientName: "", placeID: "", day: Date()) })
    }

    private static var missedStops: BackupTable<MissedStop> {
        BackupTable(title: "missed stops", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
            .init("clientName", \.clientName), .init("placeID", \.placeID), .init("address", \.address),
            .init("day", \.day), .init("reportedAt", \.reportedAt), .init("arrivedAt", \.arrivedAt),
            .init("reason", \.reason), .init("note", \.note), .init("runID", \.runID), .init("stopID", \.stopID),
            .init("routeID", \.routeID), .init("routeName", \.routeName), .init("performedByID", \.performedByID),
            .init("performedByName", \.performedByName), .init("crewReportRevision", \.crewReportRevision),
            .init("createdAt", \.createdAt)
        ], make: { MissedStop(operatorID: "", clientID: "", clientName: "", placeID: "", day: Date()) })
    }

    private static var mileage: BackupTable<MileageEntry> {
        BackupTable(title: "trips", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("date", \.date), .init("distance", \.distance),
            .init("unitRaw", \.unitRaw), .init("purpose", \.purpose), .init("routeID", \.routeID),
            .init("routeName", \.routeName), .init("clientID", \.clientID), .init("clientName", \.clientName),
            .init("note", \.note), .init("createdAt", \.createdAt)
        ], make: { MileageEntry(operatorID: "") })
    }

    private static var expenses: BackupTable<Expense> {
        BackupTable(title: "expenses", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("date", \.date), .init("amount", \.amount),
            .init("categoryRaw", \.categoryRaw), .init("item", \.item), .init("quantity", \.quantity),
            .init("unit", \.unit), .init("note", \.note), .init("clientID", \.clientID),
            .init("clientName", \.clientName), .init("routeID", \.routeID), .init("routeName", \.routeName),
            .init("receiptCapturedAt", \.receiptCapturedAt), .init("createdAt", \.createdAt)
        ], picture: BackupPicture(
            name: "receiptData", folder: Backup.receiptsFolder,
            expected: { $0.receiptCapturedAt != nil || $0.receiptData != nil },
            read: { $0.receiptData }, write: { $0.receiptData = $1 },
            // Without its receipt an expense is still an expense.
            withoutIt: ["receiptCapturedAt"],
            fetch: { context, ids in try context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { ids.contains($0.id) })) },
            streamed: true),
        make: { Expense(operatorID: "") })
    }

    private static var photos: BackupTable<StopPhoto> {
        BackupTable(title: "photos", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
            .init("routeID", \.routeID), .init("recordID", \.recordID), .init("checkID", \.checkID),
            .init("isBefore", \.isBefore), .init("caption", \.caption), .init("takenAt", \.takenAt),
            .init("capturedAt", \.capturedAt), .init("captureSourceRaw", \.captureSourceRaw),
            .init("crewReportID", \.crewReportID)
        ], picture: BackupPicture(
            name: "imageData", folder: Backup.photosFolder, expected: { _ in true },
            read: { $0.imageData }, write: { $0.imageData = $1 },
            // A job photo without its photo is nothing: left out whole.
            withoutIt: nil,
            fetch: { context, ids in try context.fetch(FetchDescriptor<StopPhoto>(predicate: #Predicate { ids.contains($0.id) })) },
            streamed: true),
        make: { StopPhoto(operatorID: "", clientID: "", routeID: "", isBefore: true, imageData: Data()) })
    }

    private static var stops: BackupTable<RouteStop> {
        BackupTable(title: "route stops", id: \.id, operatorID: nil, properties: [
            .init("id", \.id), .init("order", \.order), .init("clientID", \.clientID), .init("clientName", \.clientName),
            .init("clientPhone", \.clientPhone), .init("clientAddress", \.clientAddress),
            .init("latitude", \.latitude), .init("longitude", \.longitude), .init("isCustomStop", \.isCustomStop),
            .init("targetMinutes", \.targetMinutes), .init("actualMinutes", \.actualMinutes),
            .init("completedServiceIDs", \.completedServiceIDs), .init("completedNotes", \.completedNotes),
            .init("cantServiceReason", \.cantServiceReason), .init("cantServiceAt", \.cantServiceAt),
            .init("stopNotes", \.stopNotes), .init("placeNotes", \.placeNotes),
            .init("equipmentNotes", \.equipmentNotes), .init("expectedServiceIDs", \.expectedServiceIDs),
            .init("hasOwnServices", \.hasOwnServices), .init("propertyID", \.propertyID)
        ], parents: [BackupParent("route", \.route, id: \.id)], make: {
            let stop = RouteStop(order: 0, customName: "")
            stop.isCustomStop = false
            return stop
        })
    }

    private static var zones: BackupTable<PropertyZone> {
        BackupTable(title: "zones", id: \.id, operatorID: nil, properties: [
            .init("id", \.id), .init("label", \.label), .init("areaSquareFeet", \.areaSquareFeet),
            .init("rateType", \.rateType), .init("coordinatesData", \.coordinatesData),
            .init("elevationGrade", \.elevationGrade), .init("sortOrder", \.sortOrder)
        ], parents: [BackupParent("client", \.client, id: \.id)], make: { PropertyZone(label: "") })
    }

    private static var properties: BackupTable<Property> {
        BackupTable(title: "properties", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("label", \.label), .init("address", \.address),
            .init("latitude", \.latitude), .init("longitude", \.longitude), .init("stopNotes", \.stopNotes),
            .init("goalMinutes", \.goalMinutes), .init("expectedServiceIDs", \.expectedServiceIDs),
            .init("isActive", \.isActive), .init("sortOrder", \.sortOrder), .init("createdAt", \.createdAt),
            .init("addressNotFoundAt", \.addressNotFoundAt)
        ], parents: [BackupParent("client", \.client, id: \.id)],
        make: { Property(label: "", address: "", operatorID: "") })
    }

    private static var contracts: BackupTable<Contract> {
        BackupTable(title: "contracts", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
            .init("clientName", \.clientName), .init("name", \.name), .init("startDate", \.startDate),
            .init("endDate", \.endDate), .init("placeIDs", \.placeIDs), .init("serviceIDs", \.serviceIDs),
            .init("serviceNames", \.serviceNames), .init("pricingRaw", \.pricingRaw), .init("price", \.price),
            .init("installments", \.installments), .init("taxRate", \.taxRate),
            .init("scheduleWeekdays", \.scheduleWeekdays), .init("scheduleIntervalWeeks", \.scheduleIntervalWeeks),
            .init("triggerInches", \.triggerInches), .init("notes", \.notes), .init("signedAt", \.signedAt),
            .init("cancelledAt", \.cancelledAt), .init("renewedFromID", \.renewedFromID),
            .init("sourceProposalID", \.sourceProposalID), .init("installmentsMade", \.installmentsMade),
            .init("createdAt", \.createdAt)
        ], parents: [BackupParent("client", \.client, id: \.id)],
        make: { Contract(name: "", startDate: Date(), endDate: Date(), operatorID: "") })
    }

    private static var lineItems: BackupTable<ProposalLineItem> {
        BackupTable(title: "document lines", id: \.id, operatorID: nil, properties: [
            .init("id", \.id), .init("serviceName", \.serviceName), .init("zoneLabel", \.zoneLabel),
            .init("quantity", \.quantity), .init("unitType", \.unitType), .init("unitPrice", \.unitPrice),
            .init("lineTotal", \.lineTotal), .init("sortOrder", \.sortOrder), .init("itemNotes", \.itemNotes)
        ], parents: [BackupParent("proposal", \.proposal, id: \.id)],
        make: { ProposalLineItem(serviceName: "", zoneLabel: "", quantity: 0, unitType: "flat", unitPrice: 0) })
    }

    private static var payments: BackupTable<Payment> {
        BackupTable(title: "payments", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
            .init("amount", \.amount), .init("receivedAt", \.receivedAt), .init("method", \.method),
            .init("note", \.note), .init("createdAt", \.createdAt), .init("tipAmount", \.tipAmount),
            .init("keptAsCredit", \.keptAsCredit)
        ], parents: [BackupParent("invoice", \.invoice, id: \.id)],
        make: { Payment(amount: 0, method: "", receivedAt: Date(), operatorID: "") })
    }

    private static var credits: BackupTable<ClientCredit> {
        BackupTable(title: "client credit", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("clientID", \.clientID),
            .init("clientName", \.clientName), .init("kind", \.kind), .init("amount", \.amount), .init("date", \.date),
            .init("note", \.note), .init("createdAt", \.createdAt)
        ], parents: [BackupParent("invoice", \.invoice, id: \.id)], make: {
            let credit = ClientCredit(kind: .other, amount: 0, clientID: "", clientName: "", operatorID: "", date: Date())
            credit.kind = ""
            return credit
        })
    }

    private static var sends: BackupTable<DocumentSend> {
        BackupTable(title: "sends", id: \.id, operatorID: \.operatorID, properties: [
            .init("id", \.id), .init("operatorID", \.operatorID), .init("sentAt", \.sentAt),
            .init("channel", \.channel), .init("recipient", \.recipient)
        ], parents: [BackupParent("document", \.document, id: \.id)],
        make: { DocumentSend(operatorID: "", sentAt: Date(), channel: "", recipient: "") })
    }
}
