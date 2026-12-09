### Internal
- PlowR has a UI test target, `PlowRUITests`, with one smoke test: it launches
  the sample business, opens every tab and checks the app is still running.
  Until now nothing could tap through the app, so most help screenshots and
  every release's checks were done by hand; this is the base for scripting
  both. `scripts/test.sh --ui` runs it. It has a scheme of its own, so the
  unit test run, CI and Xcode Cloud are unchanged. A Debug-only launch
  argument, `-PlowRDemoOffline YES`, keeps such a launch off iCloud with a
  store in memory, so the tests don't depend on an iCloud account.
