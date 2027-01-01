#!/usr/bin/env bash
# Tests for release_tarball.sh. Seam: the tarball it writes, in a small repository
# and with a stand-in for gh that knows one release.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
expect() { # DESCRIPTION COMMAND...
  local what=$1
  shift
  if "$@" > /dev/null 2>&1; then printf 'ok   %s\n' "$what"; else printf 'FAIL %s\n' "$what"; fails=$((fails + 1)); fi
}

mkdir -p "$work/bin" "$work/published"
cat > "$work/bin/gh" << 'END'
#!/usr/bin/env bash
# RELEASED is the released commit, or empty. ASSETS are the release's files.
case "$1 $2" in
  "release list") if [ -n "$RELEASED" ]; then echo "$TAG"; fi ;;
  "release view") printf '%s\n' $ASSETS ;;
  "release download") cp "$PUBLISHED"/* "${@: -1}/" ;;
  "api repos/o/r/commits/v1.0.0") echo "$RELEASED" ;;
  *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
END
chmod +x "$work/bin/gh"
export PATH=$work/bin:$PATH PUBLISHED=$work/published GITHUB_REPOSITORY=o/r

repo=$work/repo
git init -q -b main "$repo"
commit() { # TEXT
  echo "$1" > "$repo/file"
  git -C "$repo" add file
  git -C "$repo" -c user.name=t -c user.email=t@example.org -c commit.gpgsign=false commit -qm "$1"
  git -C "$repo" rev-parse HEAD
}
released=$(commit released)
mkdir "$work/Arch-Sense-1.0.0"
echo published > "$work/Arch-Sense-1.0.0/file"
tar -czf "$work/published/arch-sense-1.0.0.tar.gz" -C "$work" Arch-Sense-1.0.0

run() { # RELEASED ASSETS DRY_RUN
  rm -rf "$work/out"
  (cd "$repo" && RELEASED=$1 ASSETS=$2 DRY_RUN=$3 "$here/release_tarball.sh" v1.0.0 "$work/out")
}
holds() { [[ "$(tar -xzOf "$work/out/arch-sense-1.0.0.tar.gz" Arch-Sense-1.0.0/file)" == "$1" ]]; }
summed() { (cd "$work/out" && sha256sum -c arch-sense-1.0.0.tar.gz.sha256); }
refused() { ! run "$@"; }
all="arch-sense-1.0.0.tar.gz arch-sense-1.0.0.tar.gz.sha256"

expect "a version that isn't out is made from the commit" run "" "" false
expect "and holds it" holds released
expect "with its checksum" summed
expect "a release without a tarball gets one from the commit" run "$released" "notes.txt" false
expect "and it holds the commit" holds released
expect "a run that finishes a release takes the published tarball" run "$released" "$all" false
expect "and not one of its own" holds published
commit later > /dev/null
expect "a rehearsal of a later commit works while its version is out" run "$released" "$all" true
expect "and tests that commit, not the published tarball" holds later
expect "with its own checksum" summed
expect "a real release of another commit under that version is refused" refused "$released" "$all" false
expect "and so it is when nobody says whether it's a rehearsal" refused "$released" "$all" ""

# The workflow has to ask the script, and say when it is a rehearsal.
# shellcheck disable=SC2016 # the workflow expands these
expect "release.yml uses it" grep -qF '.ci/.github/scripts/release_tarball.sh "$RELEASE_TAG" dist' "$here/../workflows/release.yml"
# shellcheck disable=SC2016
expect "and passes dry_run on" grep -qF 'DRY_RUN: ${{ inputs.dry_run }}' "$here/../workflows/release.yml"

if ((fails)); then echo "$fails test(s) failed"; exit 1; fi
echo "all tests passed"
