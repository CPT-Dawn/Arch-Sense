#!/usr/bin/env bash
# Runs workflows on a branch a workflow pushed, waits for them, and reports each
# job that passed as a commit status. A branch pushed with GITHUB_TOKEN doesn't
# start them by itself. Reports nothing unless all of them pass, and does nothing
# for a commit they have passed on before. Needs a token that may write actions
# and statuses.
#
#   check_branch.sh BRANCH WORKFLOW...
set -euo pipefail
shopt -s inherit_errexit

branch=$1
shift
api=repos/$GITHUB_REPOSITORY
sha=$(gh api "$api/commits/$branch" --jq .sha)
# The last status it writes, so a commit that lacks it isn't done.
all="all checks passed"
before=$(gh api "$api/commits/$sha/status?per_page=100" --jq ".statuses[] | select(.context == \"$all\" and .state == \"success\").context")
if [ -n "$before" ]; then echo "$branch passed its checks before"; exit 0; fi

report() { # CONTEXT URL
  gh api "$api/statuses/$sha" --silent -f state=success -f context="$1" -f target_url="$2"
}

ids=()
for workflow in "$@"; do
  # GitHub names the run it starts. Looking for one could find an earlier try.
  id=$(gh api "$api/actions/workflows/$workflow/dispatches" -f ref="$branch" -F return_run_details=true --jq '.workflow_run_id // ""')
  [ -n "$id" ] || { echo "::error::GitHub didn't say which run of $workflow it started"; exit 1; }
  tested=""
  for _ in $(seq 30); do
    tested=$(gh api "$api/actions/runs/$id" --jq .head_sha 2> /dev/null) && break
    sleep "${PAUSE:-4}"
  done
  [ "$tested" = "$sha" ] || { echo "::error::$workflow runs on ${tested:-nothing}, not on $sha. Has $branch moved?"; exit 1; }
  ids+=("$id")
done
for id in "${ids[@]}"; do
  gh run watch "$id" --repo "$GITHUB_REPOSITORY" --exit-status --interval 30 > /dev/null ||
    { echo "::error::$branch didn't pass: https://github.com/$GITHUB_REPOSITORY/actions/runs/$id"; exit 1; }
done
for id in "${ids[@]}"; do
  passed=$(gh api "$api/actions/runs/$id/jobs" --paginate \
    --jq '.jobs[] | select(.conclusion == "success") | [.name, .html_url] | @tsv')
  while IFS=$'\t' read -r job url; do
    if [ -n "$job" ]; then report "$job" "$url"; fi
  done <<< "$passed"
done
report "$all" "https://github.com/$GITHUB_REPOSITORY/commit/$sha"
