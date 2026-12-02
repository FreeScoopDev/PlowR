### Added
- **Check PlowR** (Settings → Help): one screen that says whether each thing PlowR needs is working (iCloud, Location, Notifications, Calendar, your plan, Weather, Map Pins) in plain words, green, amber or red, with the button that fixes it (Open Settings, Turn On, Restore Purchases, Refresh, Find Pins Now), plus how much space photos and receipts take and the last problems PlowR met. Before, a broken setup (Location on While Using, notifications off, iCloud full, pins never found) showed nowhere in one place. It works on every plan and changes no data; Location Always is still only asked for on the route screen.
- **Send Diagnostics** (bottom of Check PlowR, and under Contact Support): opens an email to support with what Check PlowR shows, the app and iOS versions, the device model, how many records of each kind are on the device and the recent problems, which the user reads before sending. It holds no client details: no names, phone numbers, emails, addresses, amounts, notes, invoice numbers, route names or locations. When Mail can't send, it offers the user's own mail app (filled in the same way) or the share sheet, with the address at the top of the text. Contact Support used to open an empty email with nothing support could act on.

### Changed
- The route screen's weather follows the crew: once the phone is 10 km from the place the weather is for, the next GPS fix's place replaces it. It kept the first fix's place for the whole route.

### Internal
- PlowR keeps its last 20 problems (a failed save, a file that couldn't be written to share, a calendar update or iCloud sync that failed, an address the map didn't know) in preferences, as its own words plus the error's domain and code, never the system's description, which can name a client's file. Delete Account & Data removes them with the rest of the preferences.
- `Subscription` keeps when the App Store last answered a read (`subscriptionLastChecked`), for the Plan line: not the device's own cached transactions, which answer without it.
- The support address is one constant, used by Contact Support, Send Diagnostics and the removal screen.
- Tests: a sign-out during a weather fetch with a forecast already kept posts no alert and writes nothing; signing out clears the weather's business.
