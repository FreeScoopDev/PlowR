### Internal
- CI: a `Tests` run whose macOS job GitHub cancelled before it started (no `xcode-27` runner free in 15 minutes) is now re-run automatically, up to three tries, by a new `Tests re-run` workflow. A real test failure, a run a newer push replaced, and a run of an older commit are left alone (`scripts/ci_rerun_unstarted.sh`, docs/ci.md).
