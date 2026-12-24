### Internal
- Crew sharing (in no release build yet): a stop a helper marked below trigger
  comes in as a check, listed in the Service Report as the business's own is. One
  they couldn't service comes in as a missed stop with the reason, a record of its
  own because writing it on the route's stop would mark a route the owner may be
  running. Neither is billed, counts as a visit, or completes the day's visit, and
  both are on the client's timeline with the helper's name.
- A stop passed and then done after all becomes a job in the same save that takes
  the check or missed stop away, so there is never both or neither, and its
  photos move to the job. Two devices that each took in a report agree on one.
- A check and a missed stop keep the version of the report they came from, so an
  earlier version still waiting on another device never replaces a later one or
  makes a job of a stop since passed. A job on one device that hadn't heard of a
  later pass on another goes on hold, as it does when the pass comes in itself.
- New fields for CloudKit: `CD_TriggerCheck.CD_crewReportRevision` and
  `CD_MissedStop.CD_crewReportRevision` (Int(64)), the second with the new record
  type `CD_MissedStop`.
- Backups, Delete Account & Data, deleting a client with their records, and Undo
  This Import cover missed stops.
