#!/usr/bin/env bash
# Keeps a pull request ready with what the next ordinary release will be.
#
#   release_pr.sh         on a checkout of main: commits the release on the branch
#                         release-next and writes the pull request's title and
#                         body to OUT. Pushes nothing. Does nothing when origin's
#                         release-next already starts from this commit.
#   release_pr.sh open    after it, with its READY: pushes the branch, opens or
#                         updates the pull request, and runs its checks. Needs a
#                         token that may write contents, pull requests, statuses
#                         and actions.
#
# The first prints key=value lines for GITHUB_OUTPUT:
#   ready    true when it prepared a release, current when the one prepared
#            before still holds, false when there is nothing to release, wait
#            while another release is on its way and changed when someone changed
#            the pull request by hand: leave everything as it is
#   version  the version it prepared
#   major    true when that is a major version, which waits for the owner,
#            unknown on wait and changed
#   asks     why another version waits for the owner all the same (ask_first)
set -euo pipefail
# shellcheck source=release_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/release_lib.sh"

OUT=${OUT:-$(mktemp -d)}

open() {
  local pr
  pr=$(own_pr release-next number)
  case "$READY" in
    wait | changed) return ;;
    false)
      if [ -n "$pr" ]; then gh pr close "$pr" --repo "$REPO" --comment "Nothing is waiting for a release any more."; fi
      return ;;
    # Up to date, but its checks may have failed or been cut short last time.
    current) ;;
    true)
      git push --quiet --force origin release-next
      if [ -n "$pr" ]; then
        gh pr edit "$pr" --repo "$REPO" --title "$(cat "$OUT/title")" --body-file "$OUT/body.md"
      else
        gh pr create --repo "$REPO" --head release-next --base main --title "$(cat "$OUT/title")" \
          --body-file "$OUT/body.md" --assignee "${REPO%%/*}"
      fi ;;
    *) die "READY is '$READY', which release_pr.sh never prints" ;;
  esac
  "$here/check_branch.sh" release-next "${REQUIRED_WORKFLOWS[@]}"
}
case "${1:-}" in
  "") ;;
  open) open; exit 0 ;;
  *) die "unknown command: $1" ;;
esac

# Without an open pull request, prepare it anew.
pr=$(own_pr release-next number)
if [ -z "$pr" ]; then git update-ref -d refs/remotes/origin/release-next; fi

nothing() { echo "$1" >&2; echo "ready=false"; exit 0; }
wait_for() { echo "$1" >&2; printf 'ready=wait\nmajor=unknown\n'; exit 0; }

base=$(latest_tag)
[ -n "$base" ] || nothing "nothing has been released yet"
git merge-base --is-ancestor "$base" HEAD || wait_for "$base isn't part of main yet"
[ "v$(version_in .)" = "$base" ] || wait_for "main is already at $(version_in .), which isn't released yet"

ships_something_new "$base" || nothing "nothing that ships has changed since $base"
author=$(changed_by_hand)
if [ -n "$author" ]; then
  echo "::warning::$author has changed release-next, so it was not replaced." >&2
  printf 'ready=changed\nmajor=unknown\n'
  exit 0
fi
new=$(next_version "$base")
major=false
if is_major "$new" "$base"; then major=true; fi
asks "$base"
[ "$ASKS_FAILED" = false ] || die "ask_first in release_config.sh failed"
printf 'version=%s\nmajor=%s\nasks=%s\n' "$new" "$major" "$ASKS"

if [ "$(git rev-parse --quiet --verify 'refs/remotes/origin/release-next^' || true)" = "$(git rev-parse HEAD)" ]; then
  { echo "release-next is up to date" >&2; echo "ready=current"; exit 0; }
fi
git switch --quiet --force-create release-next
prepare_release . "$new" "$base"

release_subject "$new" > "$OUT/title"
why=""
if [ "$major" = true ]; then why="is a major version${ASKS:+ ($ASKS)}"; elif [ -n "$ASKS" ]; then why="needs your yes ($ASKS)"; fi
paused=false
if undid_a_release "$base"; then paused=true; fi
{
  if [ "$paused" = true ]; then
    echo "**$base undid a release, so automatic releases are paused, security fixes included.** Merging this releases $new${why:+, which $why,} and starts them again. First make sure that \`main\` no longer has what was bad."
  elif [ -n "$why" ]; then
    echo "**$new $why, so it waits for you.** Merging this is your yes: it then releases itself, once it has passed the tests and installed on a clean Arch system."
  else
    echo "Everything that ships and has changed since $base. It releases itself in the daily run of $(date -u -d "@$(due "$base")" +%F), a week after $base, and nothing is needed from you. To release it today, merge this."
  fi
  echo
  changelog_section CHANGELOG.md "$new" | trimmed | sed 's/^## /### /'
  echo
  echo "This pull request stays up to date by itself.$([ "$paused" = true ] || echo " Security fixes don't wait for it.")"
} > "$OUT/body.md"
echo "ready=true"
