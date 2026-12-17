### Internal
- CI: the automatic re-run of a `Tests` run that GitHub never started now tries six times in all, not three, and waits ten minutes before each re-run so a runner has time to free up (`scripts/ci_rerun_unstarted.sh`, `.github/workflows/tests-rerun.yml`).
