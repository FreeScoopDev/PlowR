### Internal
- **Releases are built on the Mac, and the build number lives in the repo.**
  Xcode Cloud's Release Flow archived whatever `main` was when Start Build
  was pressed, and needed Joe in App Store Connect three times a release. Now
  `scripts/ship.sh` (a thin wrapper around the shared ship command) checks
  the release, runs the QA pre-pass and the unit tests, archives, exports,
  uploads, waits for the build to process, and tags it, from the release
  PR's merge commit only; `--rehearse` does the same on the release PR's
  branch without uploading. `CURRENT_PROJECT_VERSION` in `Versions.xcconfig`
  is now the build number that ships: it starts at 209, above Xcode Cloud's
  last build (206), and the release PR bumps it with the new
  `scripts/bump_build.sh`. Release Flow stays as the fallback; `docs/ci.md`
  says how to keep its counter ahead of the local number. A release that
  changed the SwiftData models since the last tag must carry Joe's export of
  the Production CloudKit schema (`cloudkit/production-schema.ckdb`), or the
  ship stops before building. The app itself is unchanged.
