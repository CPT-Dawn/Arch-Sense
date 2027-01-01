#!/usr/bin/env bash
# The issues that automatic releases open for the owner, each kept to one.
#
#   release_issues.sh report   after a run of security-release.yml. Takes its
#                              PLAN, ACTION, KIND, REASON, BASE, VERSION, TAG,
#                              RELEASE (the job's result), MERGE_BACK, RUN_URL
#                              and UNDO, the version it was asked to undo to
#   release_issues.sh ask      after a run of release-pr.yml: a major version,
#                              or one that ask_first has a reason for, waits for
#                              the owner. Takes MAJOR (true, false or unknown),
#                              ASKS (that reason), VERSION, CHECKS (the result
#                              of its checks) and RUN_URL
set -euo pipefail
# shellcheck source=release_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/release_lib.sh"

export GH_REPO=$REPO
OWNER=${REPO%%/*}

# The open issue this opened before, if any. Anyone can open one by that title,
# so it has to come from a workflow.
open_issue() { # TITLE
  TITLE=$1 gh issue list --state open --limit 200 --json number,title,author \
    --jq '[.[] | select(.title == env.TITLE and .author.login == "app/github-actions")][0].number // empty'
}
tell() { # TITLE BODY
  local issue
  issue=$(open_issue "$1")
  if [ -n "$issue" ]; then
    gh issue edit "$issue" --body "$2"
  else
    gh issue create --title "$1" --body "$2" --assignee "$OWNER"
  fi
}
settle() { # TITLE COMMENT
  local issue
  issue=$(open_issue "$1")
  if [ -n "$issue" ]; then gh issue close "$issue" --comment "$2"; fi
}
tag_exists() { # TAG
  local refs
  refs=$(gh api "repos/$REPO/git/matching-refs/tags/$1" --jq '.[].ref') || die "can't read whether $1 is tagged"
  grep -qxF "refs/tags/$1" <<< "$refs"
}

# Sets MISSING to where TAG hasn't arrived. An issue opens all the same when the
# AUR is down.
look_for() { # TAG
  if ! MISSING=$(missing_from "$1" | listed); then
    MISSING="some places (GitHub${AUR_PACKAGES[0]:+ or the AUR} couldn't be read, so look there for $1)"
  fi
}

report() {
  local stuck="A release needs you" pr body again="The next daily run tries again." MISSING=""
  # No other run does an undo again, and no other run closes this.
  if [ -n "${UNDO:-}" ] && { [ "$PLAN" != success ] || { [ "$RELEASE" != success ] && ! tag_exists "$TAG"; }; }; then
    tell "An undo needs you" "Going back to $UNDO [failed]($RUN_URL). Nothing was published, so users still have the release you wanted to undo, and automatic releases go on.

Nothing tries this again by itself. Run it again:

\`\`\`sh
gh workflow run security-release.yml -f undo=$UNDO
\`\`\`

Close this yourself once $UNDO is out again under a newer number."
    return
  fi
  if [ "$PLAN" != success ]; then
    tell "$stuck" "The check for a release [failed]($RUN_URL). Nothing was released. $again This closes itself once it works."
    return
  fi
  case "$ACTION" in
    hold)
      pr=$(own_pr release-next url)
      tell "$stuck" "Nothing was released: $REASON ${pr:+The release pull request is $pr. }See [the run]($RUN_URL)."
      return ;;
    none)
      if [ -n "$BASE" ]; then look_for "$BASE"; fi
      if [ -n "$MISSING" ]; then
        tell "$stuck" "$BASE never reached $MISSING. See [the run]($RUN_URL). $again"
      else
        settle "$stuck" "Settled: $REASON."
      fi
      return ;;
    release)
      if [ "$RELEASE" != success ]; then
        if ! tag_exists "$TAG"; then
          tell "$stuck" "$TAG [failed its checks]($RUN_URL), so nothing was published${AUR_PACKAGES[0]:+ and the AUR still has the last release}. $again"
          return
        fi
        look_for "$TAG"
        tell "$stuck" "$TAG is tagged, but its release [stopped halfway]($RUN_URL)${MISSING:+ and never reached $MISSING}. $again It picks up where this one stopped, and so does *Re-run failed jobs* there."
        return
      fi ;;
  esac
  if [ "$MERGE_BACK" != success ]; then
    tell "$stuck" "$TAG is out, but bringing its version and changelog back to main [failed]($RUN_URL). $again Until it works, only security fixes are released."
  else
    settle "$stuck" "$TAG is out."
  fi
  # An ordinary release needs no issue of its own: GitHub's release page has it.
  if [ "$ACTION" != release ] || [ "$KIND" = ordinary ]; then return; fi
  body=$(gh release view "$TAG" --json body --jq .body)
  # shellcheck disable=SC2153 # VERSION comes from the workflow
  gh issue create --title "$APP $VERSION was released automatically" --assignee "$OWNER" --body "$body

[$TAG on GitHub](https://github.com/$REPO/releases/tag/$TAG).${AUR_PACKAGES[0]:+ The AUR has it too.} Nothing is needed from you; close this when you have read it.

If it turns out to be bad, \`gh workflow run security-release.yml -f undo=OLDER_TAG\` ships the older one again and pauses automatic releases. \`gh workflow disable security-release.yml\` stops them."
}

ask() {
  local major="A major version needs your yes" change="A change needs your yes" title why pr base checks=""
  local rest="Security fixes still go out on their own, and everything else waits with this version."
  # shellcheck disable=SC2153 # MAJOR comes from the workflow
  if [ "$MAJOR" = unknown ]; then return; fi # another release is on its way
  if [ "$MAJOR" = true ]; then
    title=$major why="has a breaking change${ASKS:+ and needs your yes for more ($ASKS)}"
  else
    settle "$major" "No major version is waiting any more."
    title=$change why="needs your yes: $ASKS"
  fi
  if [ "$MAJOR" = true ] || [ -z "$ASKS" ]; then settle "$change" "No such change is waiting any more on its own."; fi
  if [ "$MAJOR" != true ] && [ -z "$ASKS" ]; then return; fi
  pr=$(own_pr release-next url)
  [ -n "$pr" ] || die "release-next has no open pull request to ask about"
  base=$(latest_tag)
  if undid_a_release "$base"; then rest="Until then automatic releases stay paused, security fixes included, because $base undid a release."; fi
  # shellcheck disable=SC2153 # CHECKS comes from the workflow
  if [ "$CHECKS" != success ]; then
    checks="

**Wait with that:** its checks [failed]($RUN_URL). This note goes away once they pass."
  fi
  tell "$title" "$APP $VERSION $why. So it doesn't release itself.

**To release it, open $pr and tap Merge.** Nothing else is needed: it is then tested, installed on a clean Arch system and published by itself. A failure opens an issue.$checks

To wait, do nothing. $rest"
}

case "${1:-}" in
  report) report ;;
  ask) ask ;;
  *) sed -n '2,/^set -euo/s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
