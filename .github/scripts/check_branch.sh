#!/usr/bin/env bash
# Runs workflows on a branch a workflow pushed, waits for them, and reports
# each job that passed as a commit status.
#
#   check_branch.sh BRANCH WORKFLOW.yml...
#
# GITHUB_TOKEN's pull requests start no checks by themselves, and a pull
# request ignores the checks of a run started by hand. Needs actions: write
# and statuses: write.
set -euo pipefail

branch=$1
shift
sha=$(gh api "repos/$GITHUB_REPOSITORY/commits/$branch" --jq .sha)
ids=()
for workflow in "$@"; do
  gh workflow run "$workflow" --ref "$branch"
  id=""
  for _ in $(seq 30); do
    id=$(gh run list --workflow "$workflow" --commit "$sha" --event workflow_dispatch --json databaseId --jq '.[0].databaseId // ""')
    [ -z "$id" ] || break
    sleep 4
  done
  [ -n "$id" ] || { echo "::error::$workflow did not start"; exit 1; }
  ids+=("$id")
done
for id in "${ids[@]}"; do
  gh run watch "$id" --exit-status --interval 30 > /dev/null
  gh api "repos/$GITHUB_REPOSITORY/actions/runs/$id/jobs" --paginate \
    --jq '.jobs[] | select(.conclusion == "success") | [.name, .html_url] | @tsv' |
    while IFS=$'\t' read -r job url; do
      gh api "repos/$GITHUB_REPOSITORY/statuses/$sha" --silent \
        -f state=success -f context="$job" -f target_url="$url"
    done
done
