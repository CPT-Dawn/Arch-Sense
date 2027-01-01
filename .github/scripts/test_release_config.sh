#!/usr/bin/env bash
# Tests this repository's release_config.sh on its own files, whether or not a
# release is due: test_release_scripts.sh has a scratch project with a config of
# its own. Needs cargo and every tag. Changes and publishes nothing.
#
#   test_release_config.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
# shellcheck source=release_lib.sh
source .github/scripts/release_lib.sh

work=$(mktemp -d)
tree=$work/$APP
OUT=$work/out
mkdir "$OUT"
trap 'git worktree remove --force "$tree" 2> /dev/null || true; rm -rf "$work"' EXIT
failures=0
check() { # DESCRIPTION COMMAND...
  local what=$1
  shift
  # In a subshell: die in release_lib.sh exits.
  if ("$@") > "$work/log" 2>&1; then echo "ok:   $what"; else echo "FAIL: $what"; sed 's/^/      /' "$work/log"; failures=$((failures + 1)); fi
}
has() { grep -qF -- "$2" <<< "$1"; }
lacks() { ! has "$@"; }
matches_files() { [ -n "$(git ls-files -- ":(glob)$1" ":(glob)$1/**")" ]; }

base=$(latest_tag)
last=${base#v}
new=$(next_patch "$base")

check "the crate that ships is there" test -f "$SHIPPED_CRATE"
check "the workflow that builds a release is there" test -f ".github/workflows/$BUILD_WORKFLOW"
for path in "${UNSHIPPED[@]}"; do check "UNSHIPPED's $path names files" matches_files "$path"; done
status=0
also_major "$base" || status=$?
check "also_major answers yes or no" test "$status" -le 1

# The next release from the last one's files: a security fix, then an undo.
fixes=$work/fixes.tsv
printf 'RUSTSEC-0000-0001\tBad digits\titoa\t1.0.5\t1.0.10\n' > "$fixes"
git worktree add --quiet --detach "$tree" "$base"
section() { (cd "$tree" && automatic_section "$new" "$1"); }
section "$fixes" > "$OUT/section.md"
check "a security release's section has its heading" grep -qE "^## \[${new//./\\.}\] - [0-9]{4}-[0-9]{2}-[0-9]{2}$" "$OUT/section.md"
for word in RUSTSEC-0000-0001 itoa 1.0.10; do check "and names $word" grep -qF "$word" "$OUT/section.md"; done
# A release whose changelog had another form takes main's (give_changelog).
if ! grep -qF "## [$last]" "$tree/CHANGELOG.md"; then git show HEAD:CHANGELOG.md > "$tree/CHANGELOG.md"; fi
check "it fits into the changelog" add_changelog "$tree" "$OUT/section.md" "$new" "$last"
check "above $last's" test "$(grep -m2 '^## \[[0-9]' "$tree/CHANGELOG.md" | cut -d']' -f1 | paste -sd' ')" = "## [$new ## [$last"
undone=$(GOOD=0.0.1 BAD=$last section /dev/null)
check "an undo's section names the withdrawn version" has "$undone" "$last"
check "and the one that is back" has "$undone" 0.0.1
git worktree remove --force "$tree"

# An ordinary release of what is on main now.
git worktree add --quiet --detach "$tree" HEAD
mine=$(version_in "$tree")
links() { grep -c '^\[[0-9].*\]: ' "$1/CHANGELOG.md" || true; }
before=$(links "$tree")
prepare_release "$tree" 99.0.0 "$base"
check "an ordinary release sets the version" test "$(version_in "$tree")" = 99.0.0
check "has a changelog section" test "$(changelog_section "$tree/CHANGELOG.md" 99.0.0 | wc -l)" -gt 2
check "and a link if this changelog keeps them" test "$(links "$tree")" = "$((before == 0 ? 0 : before + 1))"
check "the lockfile fits" cargo metadata --locked --format-version 1 --manifest-path "$tree/Cargo.toml"
check "the version, the changelog and VERSIONED_DOCS are all it changes" test \
  "$(printf '%s\n' CHANGELOG.md Cargo.lock Cargo.toml "${VERSIONED_DOCS[@]}" | sort)" = "$(git -C "$tree" diff --name-only HEAD^ | sort)"
for file in "${VERSIONED_DOCS[@]}"; do
  check "$file has the new version" grep -qF 99.0.0 "$tree/$file"
  check "and not the old one" lacks "$(cat "$tree/$file")" "$mine"
done

if [ "$failures" -gt 0 ]; then echo "$failures failed"; exit 1; fi
