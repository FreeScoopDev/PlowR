#!/usr/bin/env bash
# Re-runs a `Tests` run whose macOS job GitHub cancelled before it started
# (no runner picked it up: "The job was not acquired by Runner of type
# hosted"), so a pull request isn't left failed with no test having run.
# Called by .github/workflows/tests-rerun.yml; docs/ci.md says why.
#
#   scripts/ci_rerun_unstarted.sh <run-id>            # re-run if it qualifies
#   DRY_RUN=1 scripts/ci_rerun_unstarted.sh <run-id>  # say what it would do
#   ATTEMPT=1 ...                                     # judge an earlier attempt
#   PAUSE_SECONDS=600 ...                             # wait first (the workflow does)
#
# It re-runs only when ALL of these hold, and says which one didn't:
#   - the run failed (a run a newer push replaced is "cancelled", not "failed");
#   - a job was cancelled with no step run and no runner, and no job failed;
#   - this was attempt 1 to 5 (six tries at most);
#   - the run's commit is still the head of its pull request, or of main (a
#     re-run of an older commit would cancel the newer run in its group).
# With PAUSE_SECONDS it waits that long before re-running, to give GitHub's
# runners time to free up, and checks the commit is still the head afterwards.
# Needs `gh` with GH_TOKEN, and GH_REPO or a checkout to name the repository.
set -euo pipefail

RUN_ID="${1:?usage: ci_rerun_unstarted.sh <run-id>}"
MAX_ATTEMPTS=6
skip() { echo "Not re-running: $1"; exit 0; }

run=$(gh api "repos/{owner}/{repo}/actions/runs/$RUN_ID")
attempt="${ATTEMPT:-$(jq -r .run_attempt <<<"$run")}"
sha=$(jq -r .head_sha <<<"$run")
event=$(jq -r .event <<<"$run")
branch=$(jq -r .head_branch <<<"$run")

if [[ -n "${ATTEMPT:-}" ]]; then
  conclusion=$(gh api "repos/{owner}/{repo}/actions/runs/$RUN_ID/attempts/$attempt" --jq .conclusion)
else
  conclusion=$(jq -r .conclusion <<<"$run")
fi
[[ "$conclusion" == "failure" ]] || skip "attempt $attempt ended as '$conclusion', not a failure."
(( attempt < MAX_ATTEMPTS )) || skip "attempt $attempt was the last of $MAX_ATTEMPTS."

jobs=$(gh api "repos/{owner}/{repo}/actions/runs/$RUN_ID/attempts/$attempt/jobs" --paginate --jq '.jobs[]' | jq -s .)
failed=$(jq '[.[] | select(.conclusion == "failure" or .conclusion == "timed_out")] | length' <<<"$jobs")
(( failed == 0 )) || skip "$failed job(s) really failed."
unstarted=$(jq '[.[] | select(.conclusion == "cancelled" and ((.steps // []) | length) == 0
                             and ((.runner_name // "") == ""))] | length' <<<"$jobs")
(( unstarted > 0 )) || skip "no job was cancelled before it started."

# The pause comes before the head check, so a push made meanwhile is seen.
if [[ -z "${DRY_RUN:-}" && "${PAUSE_SECONDS:-0}" -gt 0 ]]; then
  echo "Attempt $attempt never started. Waiting ${PAUSE_SECONDS}s before re-running."
  sleep "$PAUSE_SECONDS"
fi

case "$event" in
  pull_request)
    current=$(gh api "repos/{owner}/{repo}/commits/$sha/pulls" \
      --jq "[.[] | select(.state == \"open\" and .head.sha == \"$sha\")] | length")
    (( current > 0 )) || skip "$sha is no longer the head of an open pull request."
    ;;
  push)
    head=$(gh api "repos/{owner}/{repo}/branches/$branch" --jq .commit.sha)
    [[ "$head" == "$sha" ]] || skip "$sha is no longer the head of $branch."
    ;;
  *) skip "event '$event' isn't one this handles." ;;
esac

echo "Attempt $attempt of run $RUN_ID: $unstarted job(s) cancelled before starting, on $sha."
if [[ -n "${DRY_RUN:-}" ]]; then
  echo "Dry run: would re-run the failed jobs."
  exit 0
fi
gh run rerun "$RUN_ID" --failed
echo "Re-run started (attempt $((attempt + 1)) of $MAX_ATTEMPTS)."
