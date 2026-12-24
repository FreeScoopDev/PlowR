### Internal
- Crew sharing (in no release build yet): once a helper's job, below-trigger check,
  or missed stop is saved in the business's records, PlowR writes a receipt to
  iCloud, and the helper's phone says it was received. Never before the save, and a
  receipt that a stop in between kept from going is written at the next start. A
  receipt counts only if the business's own account wrote it last.
- A job, check, missed stop, or photo the owner deletes doesn't come back when
  iCloud brings its report or picture again: on this device, on another of the
  business's, or on a new phone. The receipt says it was deleted, and the helper still
  reads "received", for the week their phone keeps the job; until then the job's delete
  question says so, once the receipt has gone. A deleted photo has a receipt even when
  its report has left iCloud. A job the helper changes after
  that is held for the owner to decide.
- A report the business has received, but whose job isn't on this device, waits for
  it instead of making a second one. After three days it can be added by hand.
- A late photo of a deleted job goes to the client's gallery, as the job's other
  photos did.
- Nothing is made of a report while the fetch that brought it is cut short: the
  receipt that says its job was deleted may be in the part still to come.
- Crew sharing's state file is set aside, not written over, when it can't be read
  and sharing is started again. The pictures it named stay. One that couldn't be read
  only for a moment is read again and kept, with the receipts and deletes waiting in it,
  what the owner deleted since, and what crew sent since. A delete written in one set
  aside still counts if it can be read later.
- Stop Sharing right after such a moment no longer says sharing was turned off elsewhere.
- A receipt iCloud refuses over a copy that can't be read as one goes on top of that
  copy, instead of being refused without end. The business's own from a newer PlowR is
  left as it is, and this one waits.
