#!/usr/bin/env bash
# The end of a run of security-release.yml, on a checkout of main: merges the
# release's tag into main through a pull request, and clears up. Safe to run
# again. Needs a token that may write contents, pull requests, statuses and
# actions.
#
#   bring_back.sh TAG      with DRY_RUN=true it only clears up
set -euo pipefail
# shellcheck source=release_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/release_lib.sh"

tag=$1

# The branch that carried the release commit. An earlier try may have deleted it.
drop_branch() {
  local there
  there=$(git ls-remote --heads origin refs/heads/security-release)
  if [ -n "$there" ]; then git push --quiet origin --delete security-release; fi
}
start() { gh workflow run "$1" --repo "$REPO" || echo "::warning::$1 did not start; its daily run catches up."; }

if [ "${DRY_RUN:-false}" = true ]; then drop_branch; exit 0; fi
if ! is_tagged "${tag#v}"; then echo "$tag was not released."; exit 0; fi

git switch --quiet --force-create release-back
"$here/security_release.sh" merge-back "$tag"
merged=false
# Nothing to merge when main itself was released, or an earlier try did it.
if [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]; then
  git push --quiet --force origin release-back
  number=$(own_pr release-back number)
  if [ -z "$number" ]; then
    gh pr create --repo "$REPO" --head release-back --base main \
      --title "chore(release): bring $tag back to main" \
      --body "$tag was released automatically from its own branch. This gives main its version number, changelog entry and tag. It merges itself once the checks pass."
    number=$(own_pr release-back number)
  fi
  "$here/check_branch.sh" release-back "${REQUIRED_WORKFLOWS[@]}"
  # A merge commit, not a squash: the tag has to become part of main.
  gh pr merge "$number" --repo "$REPO" --auto --merge
  for _ in $(seq 30); do
    state=$(gh pr view "$number" --repo "$REPO" --json state --jq .state)
    if [ "$state" = MERGED ]; then break; fi
    sleep "${PAUSE:-10}"
  done
  [ "$state" = MERGED ] || die "pull request #$number did not merge"
  merged=true
fi
drop_branch

# Closes the release pull request, or starts the next one.
start release-pr.yml
# A version that was merged on main while a security fix went first is next, and
# so is a fix that only all of main has. Only after a merge: a run that changed
# nothing would start the next one without end.
if [ "$merged" = true ]; then
  if ! is_tagged "$(version_in .)" || grep -q '^Stays open: ' <<< "$(git for-each-ref --format='%(contents)' "refs/tags/$tag")"; then
    start security-release.yml
  fi
fi
