#!/usr/bin/env bash
# Tests for pin_linuwu.sh, and that the package builds nothing but the pinned
# commit. Seam: the PKGBUILD, with a local repository as upstream. Needs makepkg.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
package=$here/../../packaging/aur/linuwu-sense-dkms-git
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
expect() { # DESCRIPTION COMMAND...
  local what=$1
  shift
  if "$@" >/dev/null 2>&1; then printf 'ok   %s\n' "$what"; else printf 'FAIL %s\n' "$what"; fails=$((fails + 1)); fi
}
upstream() { git -C "$work/up.git" -c user.name=t -c user.email=t@example.org -c commit.gpgsign=false "$@"; }
commit() { upstream commit -q --allow-empty -m "$1"; upstream rev-parse HEAD; }
git init -q -b main "$work/up.git"
old=$(commit one)
new=$(commit two)
project() { # COMMIT-LINE
  rm -rf "$work/pkg"
  cp -R "$package" "$work/pkg"
  sed -i -E "s|^url=.*|url='file://$work/up'|; s|^_commit=.*|$1|" "$work/pkg/PKGBUILD"
  cp "$work/pkg/PKGBUILD" "$work/before"
}
run() { "$here/pin_linuwu.sh" "$work/pkg"; }
has() { grep -qx "_commit=$1" "$work/pkg/PKGBUILD"; }
only_commit_changed() { [[ "$(grep -v '^_commit=' "$work/before")" == "$(grep -v '^_commit=' "$work/pkg/PKGBUILD")" ]]; }
refused() { ! run; }

project "_commit=$old"
run
expect "a newer upstream commit becomes the pin" has "$new"
expect "and nothing else changes" only_commit_changed
run
expect "the latest commit stays" has "$new"
project "_commit=$old # held"
run
expect "a held commit stays, and the marker isn't published" has "$old"
project "_commit=main"
expect "a branch is refused" refused
project "_commit=$old"
mv "$work/up.git" "$work/up.git.away"
expect "an upstream that doesn't answer is an error" refused
expect "and the pin stays" has "$old"
mv "$work/up.git.away" "$work/up.git"

# Every remote source, so that a second one can't float either.
sources=$(cd "$package" && makepkg --printsrcinfo | sed -n 's/^\tsource = //p')
pinned() { ! grep -F '://' <<<"$sources" | grep -vE '#commit=[0-9a-f]{40}$'; }
expect "the package has a remote source" grep -qF '://' <<<"$sources"
expect "and each is pinned to one commit" pinned
# makepkg gets the pinned commit although upstream has a newer one.
project "_commit=$old"
(cd "$work/pkg" && SRCDEST="$work/srcdest" BUILDDIR="$work/build" makepkg --nodeps --nobuild --noprepare --noconfirm >"$work/log" 2>&1) || cat "$work/log"
expect "makepkg takes the pinned commit, not the latest" grep -qx "pkgver=r1.${old:0:7}" "$work/pkg/PKGBUILD"

if ((fails)); then echo "$fails test(s) failed"; exit 1; fi
echo "all tests passed"
