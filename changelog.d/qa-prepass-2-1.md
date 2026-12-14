### Internal
- **The QA pre-pass covers what 2.1 added, and runs at every release.** Joe
  rarely works through the QA cards by hand, so the steps a simulator can
  make shouldn't wait for him. Seven new checks: Send Reminders (each overdue
  client once, with their count and total, from both ways in), photo labels
  (on the thumbnail and in the Photos filter), the Service Report's period
  (a running contract, This Year, Last 30 Days), a pay link pasted whole into
  a new payment method, the paywall's Redeem button, the route's date (a
  morning and an evening start, by launching the app in a time zone where it
  is that hour: no clock override was added), and the Schedule's Invoiced
  chip. Each was shown to fail with the app broken on purpose.
  `docs/qa-prepass.md` lists every 2.1 step as simulator or device only, and
  says what happens at every release: the pre-pass runs on the release's
  commit, its result goes on the Ship Card, and device-only steps are listed
  as untested unless Joe ran them. The sample business gets the extra records
  these checks read only with a new Debug-only launch argument
  (`-PlowRDemoQA YES`); the app itself is unchanged.
- **The pre-pass's dark-mode check can no longer pass in light mode.** On a
  simulator created for that run it saved twelve light screenshots and
  passed: a new simulator ignored the request for dark appearance, and the
  check only asserted that screens opened. It now measures the screen and
  fails unless Home, Clients, Documents and Settings are dark; the script
  boots a new simulator once, switching its appearance, which is what makes
  the request take; and `large-text` asserts the text really is larger than
  at the default size.
