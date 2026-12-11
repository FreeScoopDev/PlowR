### Added
- **Route date.** Start a route after midnight for the evening's visits and
  you can now say so: the route screen shows "Route date: Fri, Dec 11" with
  Change, which offers that day and the day before. The route then completes
  the visits scheduled on the date you pick. Before this, a route started at
  12:20 AM counted for the new day and the evening's visits stayed undone.
  Only routes started between midnight and noon show it, and the date stays
  put once the first stop is recorded. Start and finish times, and the
  contract a job is billed under, go by the real clock as before.

### Fixed
- A route that ran past midnight could be taken for the next day's visit when
  that visit was marked done on the Schedule, so the next day's work was never
  billed. Each job now keeps the date of the route that did it.

### Internal
- `ServiceRecord` has a new CloudKit field (`CD_runDay`, Date/Time): deploy
  the schema to Production before the next release. Without it, jobs recorded
  on a route can't sync from the App Store build.
