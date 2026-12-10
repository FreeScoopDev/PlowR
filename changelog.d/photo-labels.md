### Added
- Photo labels: a job photo can say what it shows, on top of Before or After:
  Damage, Existing Damage, Blocked, Ice, Treated or Other. A tester had
  photos of damage and of a blocked drive, which are neither. In Record
  Services, tap a photo you've added; on a client's Photos page, open the
  photo. The label is optional and never asked for. It shows on the photo's
  thumbnail, prints under it on the Service Report ("Before, Damage, taken
  3:10 AM"), and the Photos filter lists the labels that client's photos have.

### Internal
- The label is kept in `StopPhoto.caption`, which was stored, synced and backed
  up but never written, so there is no CloudKit change and older versions show
  it as the photo's Caption.
- A photo caption on the Service Report takes a third line when it needs one:
  a labeled photo from another day would have lost its time.
