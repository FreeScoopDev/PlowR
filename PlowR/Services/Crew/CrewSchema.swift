import Foundation

/// The crew container's record types as iCloud stores them: every field of
/// the eight crew types and its iCloud type. One table, read three ways:
/// the mapping uses it to read a fetched record (a number is a whole number,
/// a decimal or a yes/no only by what the field is), `ckdb()` writes the
/// schema file imported into the crew container's Development database
/// (`cloudkit/crew-schema.ckdb`), and `CrewCloudRecordTests` checks that it
/// matches the fields the typed records in `CrewRecords.swift` write.
///
/// No field is QUERYABLE, SEARCHABLE or SORTABLE: the sync engine fetches
/// changes and never queries, and an index costs storage.
nonisolated enum CrewSchema {
    nonisolated enum Kind: Equatable {
        case text, whole, decimal, bool, date, textList, asset

        /// The type's name in a schema file. A yes/no is a whole number in
        /// iCloud.
        var ckdbType: String {
            switch self {
            case .text: "STRING"
            case .whole, .bool: "INT64"
            case .decimal: "DOUBLE"
            case .date: "TIMESTAMP"
            case .textList: "LIST<STRING>"
            case .asset: "ASSET"
            }
        }
    }

    /// A photo's picture: a file, not one of `CrewRecord`'s fields.
    static let imageField = "image"

    /// Every crew type's fields, `format` included.
    static let fields: [String: [String: Kind]] = [
        CrewRecordType.business.rawValue: [
            "format": .whole, "businessID": .text, "companyName": .text, "phone": .text, "crewActive": .bool,
            "minimumAppVersion": .text
        ],
        CrewRecordType.route.rawValue: [
            "format": .whole, "routeID": .text, "name": .text, "createdAt": .date
        ],
        CrewRecordType.stop.rawValue: [
            "format": .whole, "stopID": .text, "routeID": .text, "order": .whole, "clientID": .text,
            "propertyID": .text, "name": .text, "phone": .text, "address": .text, "latitude": .decimal,
            "longitude": .decimal, "isCustomStop": .bool, "targetMinutes": .whole, "stopNotes": .text,
            "placeNotes": .text, "equipmentNotes": .text, "expectedServiceIDs": .textList
        ],
        CrewRecordType.service.rawValue: [
            "format": .whole, "serviceID": .text, "name": .text, "category": .text, "unitType": .text,
            "unitLabel": .text, "isActive": .bool, "sortOrder": .whole
        ],
        CrewRecordType.receipt.rawValue: [
            "format": .whole, "reportID": .text, "importedAt": .date, "serviceRecordID": .text, "problem": .text,
            "revision": .whole
        ],
        CrewRecordType.run.rawValue: [
            "format": .whole, "runID": .text, "routeID": .text, "routeName": .text, "memberID": .text,
            "memberName": .text, "startedAt": .date, "endedAt": .date, "currentStopID": .text,
            "completedCount": .whole, "totalStops": .whole, "updatedAt": .date
        ],
        CrewRecordType.stopReport.rawValue: [
            "format": .whole, "runID": .text, "stopID": .text, "routeID": .text, "clientID": .text,
            "propertyID": .text, "clientName": .text, "address": .text, "outcome": .text,
            "cantServiceReason": .text, "startedAt": .date, "finishedAt": .date, "minutes": .whole,
            "arrivedAt": .date, "leftAt": .date, "completedServiceIDs": .textList, "quantities": .textList,
            "serviceNames": .textList, "customItemNames": .textList,
            "notes": .text, "memberID": .text, "memberName": .text, "appVersion": .text, "revision": .whole
        ],
        CrewRecordType.photo.rawValue: [
            "format": .whole, "reportID": .text, "isBefore": .bool, "takenAt": .date, "capturedAt": .date,
            "captureSource": .text, "caption": .text, imageField: .asset
        ]
    ]

    /// The crew container's whole schema, as `cktool import-schema` takes it
    /// and `export-schema` gives it back: the crew types by name, each field
    /// without an index, then CloudKit's own two types as they were.
    static func ckdb() -> String {
        var lines = ["DEFINE SCHEMA", ""]
        for type in CrewRecordType.allCases.sorted(by: { $0.rawValue < $1.rawValue }) {
            let own = (fields[type.rawValue] ?? [:]).sorted { $0.key < $1.key }
                .map { ($0.key, $0.value.ckdbType) }
            let all = systemFields + own
            let width = all.map(\.0.count).max() ?? 0
            lines.append("    RECORD TYPE \(type.rawValue) (")
            for (name, kind) in all {
                lines.append("        \(name.padding(toLength: width, withPad: " ", startingAt: 0)) \(kind),")
            }
            lines += ["        GRANT WRITE TO \"_creator\",", "        GRANT CREATE TO \"_icloud\",",
                      "        GRANT READ TO \"_world\"", "    );", ""]
        }
        lines += cloudKitTypes
        return lines.joined(separator: "\n")
    }

    private static let systemFields = [
        ("\"___createTime\"", "TIMESTAMP"), ("\"___createdBy\"", "REFERENCE"), ("\"___etag\"", "STRING"),
        ("\"___modTime\"", "TIMESTAMP"), ("\"___modifiedBy\"", "REFERENCE"), ("\"___recordID\"", "REFERENCE")
    ]

    /// `Users` and `cloudkit.share`, kept as they are: importing a schema
    /// without them would try to remove them.
    private static let cloudKitTypes = [
        "    RECORD TYPE Users (",
        "        \"___createTime\" TIMESTAMP,",
        "        \"___createdBy\"  REFERENCE,",
        "        \"___etag\"       STRING,",
        "        \"___modTime\"    TIMESTAMP,",
        "        \"___modifiedBy\" REFERENCE,",
        "        \"___recordID\"   REFERENCE,",
        "        roles           LIST<INT64>,",
        "        GRANT WRITE TO \"_creator\",",
        "        GRANT READ TO \"_world\"",
        "    );",
        "",
        "    RECORD TYPE \"cloudkit.share\" (",
        "        \"___createTime\"               TIMESTAMP,",
        "        \"___createdBy\"                REFERENCE,",
        "        \"___etag\"                     STRING,",
        "        \"___modTime\"                  TIMESTAMP,",
        "        \"___modifiedBy\"               REFERENCE,",
        "        \"___recordID\"                 REFERENCE,",
        "        \"cloudkit.thumbnailImageData\" BYTES,",
        "        \"cloudkit.title\"              STRING,",
        "        \"cloudkit.type\"               STRING,",
        "        GRANT WRITE TO \"_creator\",",
        "        GRANT CREATE TO \"_icloud\",",
        "        GRANT READ TO \"_world\"",
        "    );",
        ""
    ]
}
