### Internal
- Crew sharing (in no release build yet): when a helper changes a job after it
  came in, only what they changed is written to the job, and only where the
  owner hasn't changed it since. A service, an amount, or a time the job didn't
  take is kept with it and pointed out. An invoice never changes, nor the
  services, times, or billing of a job on one.
- A done job a helper later marks below trigger or couldn't service stays in
  the log and off every bill until the owner has answered. Done again, it is
  billable again.
- Two people's jobs at one place on one day are both kept, and one of them is
  off every bill until the owner has chosen. That holds too when each came from
  a device that hadn't heard of the other, and an older PlowR shows the job as
  no charge. Two such jobs no longer share a visit. Two devices that each held
  another of the two agree on one, an answer is for both, and a hold goes when
  the other job is deleted, also when there is work there the day before or
  after. A hold keeps the day it was placed by, so devices in different time
  zones don't undo each other's.
- Saving a job's page that was open while a helper's change came in no longer
  puts the older version back, and an answer to a hold is kept by the merge of
  two devices' copies. That merge takes in a helper's later version as an
  import does, and Bill for This Work turned off stays off.
