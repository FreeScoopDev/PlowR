### Internal
- Crew sharing (in no release build yet): a helper's done report becomes a job
  in the business's Service Log, by the same rules as the business's own Done,
  so the day's visit is completed, its series goes on, and an invoice made
  ahead takes the job. One report is one job however often it arrives, because
  the job keeps the report's ID, and what the owner corrected on it stays.
- A helper's report never carries a price, so its services are kept on the job
  with none and the job can't be billed yet: a $0 line must never go out as if
  it had been priced. Saving the job's page keeps those lines.
- A job, a Below Trigger check, and a job photo can say which helper they came
  from. The name goes by iCloud's ID for whoever made the report, never by what
  the phone wrote about itself. Backups carry the new fields.
- Nothing a helper sent is dropped. A job that couldn't be saved leaves its
  report on the phone to be tried again, with nothing half made, and a report
  that can't be a job yet (its client or run isn't here, or it doesn't say
  which stop or when) is kept with the reason.
- Two people's jobs for one visit, which two devices can make, are no longer
  folded into one as if they were copies.
- Work at a client's main place always finds that place's visit, whichever way
  the place was written, and a visit kept for a deleted client is completed
  without booking the next one.
