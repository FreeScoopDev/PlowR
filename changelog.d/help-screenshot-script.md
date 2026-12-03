### Internal
- `scripts/help_screenshots.sh` retakes the help page's screenshots that the
  Debug demo launch arguments reach on their own (setup's first page, the
  Schedule tab, the route screen), on a simulator of its own, and rebuilds
  the page. Until now every retake was by hand, so the images went stale
  after each release. Screens that need a tap stay manual, listed in
  `docs/help/SCREENSHOTS.md`: PlowR has no UI test target to drive them.
