### Added
- A red card on Home when changes stop reaching iCloud: "iCloud is full", or "Changes aren't reaching iCloud" when uploads keep failing, saying since when, that the changes are safe on the device, and where to fix it, with Open Settings. It can't be closed and goes by itself after the next upload that works. PlowR couldn't tell before: a full iCloud could leave weeks of work on one device with nothing said. A passing problem (no signal, iCloud busy) shows only after a day.
- Settings > Data & Backup shows when PlowR last uploaded to and received from iCloud, and the last problem.
- iCloud changes from other devices can now arrive while PlowR is closed (the remote-notification background mode), not only while it's open.

### Changed
- Settings says "Data Backed Up to iCloud" only after an upload has worked with nothing failed since; it said so whenever the iCloud account was available, even with iCloud full.
- With iCloud signed in and sync on, Delete Everything waits, up to a minute, for iCloud to take the deletions before signing out, on a "Removing your data from iCloud…" screen. It counts as confirmed only once an upload that started after the last deletion was saved has worked, with none still running: an earlier upload may carry only some of the deletions. If iCloud doesn't confirm, or can't say whether the account is signed in, it says so and asks to open PlowR once more with a signal. Closing the app straight after could leave the deletions unsent. On a device whose iCloud data hasn't arrived yet (nothing here, first import not done), it deletes nothing and says to try again in a few minutes or from another device, instead of signing out as if there were nothing to delete.
- Before a new device's first iCloud import has finished, making a contract payment's deleted invoice again no longer says the payment hasn't been billed: another device's invoice may still be on its way.

### Fixed
- A database that can't open no longer crashes PlowR: it says why (phone locked, device full, or something else), that nothing was deleted, and offers Try Again, which also runs by itself when the phone is unlocked and when PlowR comes back. The data stays where it is; only a store that can't be migrated is archived, as before.
- A contract payment whose only invoice left is void, after its live copy was deleted on another device, offers Make Invoice again instead of only the void one.

### Internal
- `CloudImportWatch`, the one observer of iCloud sync's events, now passes every finished import and export to `SyncHealth` and keeps whether an import worked. The photo shrink pass counts as done only after one did, and a pass that went through everything runs at most once per launch (or once more after the import).
