### Internal
- Crew sharing (in no release build yet): when two devices' copies of a helper's
  job are merged, one that says the stop was done after all no longer bills a job
  the owner had said not to bill. As when that report comes in itself, the job
  stays off the bill and says that it changed.
- A job on hold whose other copy is on an invoice is billable again once that
  invoice is voided, where it had read No Charge though nobody chose that.
- A job that lost what it had of its report goes on hold when another device says
  the stop was passed, where the pass was dropped without a word.
- When such a merge drops the owner's Don't Bill and the job is on an invoice, the
  job says that it changed. The invoice stays as it is.
- A helper's photos come in with their job, any number of them, or with the check
  or missed stop of a stop they passed. One that comes before its report waits,
  and one that comes later is added, to an invoiced job too, whose bill stays as
  it is. Each is stored no larger than the business's own and without a location.
- A photo is stored once, also when two devices each take it in, and one the
  owner deletes doesn't come back on that device. The devices tell the two copies
  apart by the time it was saved, which each sets for itself within the same
  minute; without that each could delete the copy the other keeps.
- A picture that can't be read is fetched from iCloud once more. If that is no
  better the job's page says "1 photo couldn't be read.", and iCloud's copy stays.
  It doesn't say so of a photo another device could read. A picture cut short
  counts as one that can't be read.
- A picture left behind when the app stopped partway is deleted at the next import,
  but none is while the file that lists them can't be read.
