import Foundation
import SwiftData

/// What Home (`DashboardView`) loads: the signed-in business's rows of each
/// table, not every row on the device. Every figure on Home is worked out
/// from this business's records (or from records keyed by their IDs), so
/// leaving the rest out changes nothing shown. No date bound: Home's
/// figures (money owed, payments due, the Pipeline, routes' last runs)
/// reach back to any date.
enum HomeQueries {
    static func profiles(_ operatorID: String) -> Predicate<BusinessProfile> {
        #Predicate { $0.operatorID == operatorID }
    }

    static func clients(_ operatorID: String) -> Predicate<Client> {
        #Predicate { $0.operatorID == operatorID }
    }

    static func visits(_ operatorID: String) -> Predicate<ScheduledVisit> {
        #Predicate { $0.operatorID == operatorID }
    }

    static func routes(_ operatorID: String) -> Predicate<PlowRoute> {
        #Predicate { $0.operatorID == operatorID }
    }

    static func documents(_ operatorID: String) -> Predicate<Proposal> {
        #Predicate { $0.operatorID == operatorID }
    }

    static func records(_ operatorID: String) -> Predicate<ServiceRecord> {
        #Predicate { $0.operatorID == operatorID }
    }

    static func contracts(_ operatorID: String) -> Predicate<Contract> {
        #Predicate { $0.operatorID == operatorID }
    }

    static func services(_ operatorID: String) -> Predicate<ServiceItem> {
        #Predicate { $0.operatorID == operatorID }
    }

    static func checks(_ operatorID: String) -> Predicate<TriggerCheck> {
        #Predicate { $0.operatorID == operatorID }
    }
}
