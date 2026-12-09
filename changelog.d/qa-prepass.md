### Internal
- A QA pre-pass: `scripts/qa_prepass.sh <commit>` builds that commit by
  itself, runs the standing regression steps a simulator can make
  (`QAPrepassTests`: force-quit and resume mid-route, Undo Complete Stop, the
  recap and one job per stop, invoice totals across the invoice, Documents
  and Home, the main screens in dark mode and at the largest text size,
  wording for a lawn-only business, Delete Everything) and leaves a
  screenshot of every step and a report in a folder outside the repository.
  Every release these were worked by hand on a phone, including steps a
  simulator could have shown to be broken first; now device time goes to
  what needs a device. `docs/qa-prepass.md` lists every standing regression
  step as simulator or device only, with the reason. Like the other UI tests
  it never runs on CI or Xcode Cloud.
- Debug-only launch arguments for it: `-PlowRDemoKeepStore YES` keeps the
  offline sample store in a file of its own between launches (the
  force-quit check needs the store to outlive the app),
  `-PlowRDemoWipeStore YES` starts that file afresh, and
  `-PlowRDemoNoSeed YES` signs in without adding the sample business. A
  Release build has none of them.
