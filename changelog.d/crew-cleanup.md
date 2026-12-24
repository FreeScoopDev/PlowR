### Internal
- Crew sharing (in no release build yet): a helper's report and its photos are deleted
  from the shared iCloud space a week after the business has them, so they don't use
  its storage twice and every helper's phone doesn't download them for good. Only when
  iCloud has the business's own receipt for them, this device has the job, check, or
  missed stop in that version, or the owner deleted it, and an upload of PlowR's own
  records that began after the save has worked: losing the phone right after an import
  loses nothing. Anything not known means it stays.
- A run goes a week after it ended, once its reports have gone, or a month after its
  last change. A receipt outlives its report and goes after 90 days.
- iCloud is asked first whether it still has the same: a change a helper made since, or
  a receipt written over, keeps the record there. Its answer is good for two minutes,
  whatever the phone's clock is set to: a
  delete that waited longer for a connection is dropped, and iCloud is asked again after
  the next fetch. A delete that iCloud refuses isn't asked for again until the next
  launch.
- If a helper's report is gone from the shared space and the business hasn't said it has
  that version, their phone sends it again, once each time PlowR is opened. A phone that
  was away for over a week keeps the report until it has read the shared space, and one
  whose receipt has been deleted too isn't sent again: the business had it. What it
  heard is kept if PlowR is ended or a slow read is cut short, and the read goes on from
  where it was. If the crew ends or the Apple Account changes first, the report is kept
  and named with the other jobs that weren't sent.
- An old receipt stays while its report, or a photo of it, waits here or may still come.
- A report that comes after its run was deleted still counts for the run's day, and has
  the route's name from then.
- A Debug build can shorten the week for device checks (`-PlowRCrewCleanupMinutes 5`).
- PlowR keeps when the last upload that worked began, not only when it ended. One that
  was running at the save never counts for it, even if the phone's clock went back.
- A report waiting on this device stays listed when another device cleans up its copy
  in iCloud.
- Stop Sharing no longer says sharing was turned off elsewhere when crew sharing's
  state file could be read only while iCloud was deleting the shared space.
