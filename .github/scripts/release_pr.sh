#!/usr/bin/env bash
# Keeps a pull request ready with what the next ordinary release will be.
# Run on a checkout of main. Commits the release on the branch release-next and
# writes the pull request's title and body to OUT. Pushes and publishes nothing.
# Does nothing when origin's release-next already starts from this commit.
#
# Prints key=value lines for GITHUB_OUTPUT:
#   ready    true when it prepared a release, current when the one prepared
#            before still holds, false when there is nothing to release, wait
#            while another release is on its way: leave everything as it is
#   version  the version it prepared
#   major    true when that is a major version, which waits for the owner,
#            unknown on wait
#   asks     why another version waits for the owner all the same (ask_first)
set -euo pipefail
# shellcheck source=release_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/release_lib.sh"

OUT=${OUT:-$(mktemp -d)}

nothing() { echo "$1" >&2; echo "ready=false"; exit 0; }
wait_for() { echo "$1" >&2; printf 'ready=wait\nmajor=unknown\n'; exit 0; }

base=$(latest_tag)
[ -n "$base" ] || nothing "nothing has been released yet"
git merge-base --is-ancestor "$base" HEAD || wait_for "$base isn't part of main yet"
[ "v$(version_in .)" = "$base" ] || wait_for "main is already at $(version_in .), which isn't released yet"

ships_something_new "$base" || nothing "nothing that ships has changed since $base"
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
{
  if [ "$major" = true ] || [ -n "$ASKS" ]; then
    if [ "$major" = true ]; then why="is a major version${ASKS:+ ($ASKS)}"; else why="needs your yes ($ASKS)"; fi
    echo "**$new $why, so it waits for you.** Merging this is your yes: it then releases itself, once it has passed the tests and installed on a clean Arch system."
  else
    echo "Everything that ships and has changed since $base. It releases itself in the daily run of $(date -u -d "@$(due "$base")" +%F), a week after $base, and nothing is needed from you. To release it today, merge this."
  fi
  echo
  changelog_section CHANGELOG.md "$new" | trimmed | sed 's/^## /### /'
  echo
  echo "This pull request stays up to date by itself. Security fixes don't wait for it."
} > "$OUT/body.md"
echo "ready=true"
