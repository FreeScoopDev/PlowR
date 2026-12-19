### Internal
- The QA pre-pass no longer fails a check now and then with "Scoops.PlowR
  crashed", or leaves a crash report after its last check. Ending a route
  kept its Live Activity up for 30 seconds; when they were up and the app
  wasn't running, iOS launched it in the background with none of the test's
  arguments, and the unsigned test build opened iCloud and was ended. In an
  offline demo launch (Debug builds only: the UI tests and the pre-pass) the
  Live Activity is now dismissed at once. Nothing changes in a release
  build, which keeps the 30 seconds.
