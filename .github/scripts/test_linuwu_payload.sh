#!/usr/bin/env bash
# Tests for linuwu_payload.sh. Seam: its output and the two folders. Needs makepkg.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
expect() { # DESCRIPTION COMMAND...
  local what=$1
  shift
  if "$@" >/dev/null 2>&1; then printf 'ok   %s\n' "$what"; else printf 'FAIL %s\n' "$what"; fails=$((fails + 1)); fi
}
pkgbuild() { # PKGVER PKGREL
  printf "pkgname=linuwu-sense-dkms-git\n_commit=${1#*.}\npkgver=%s\npkgrel=%s\npkgdesc=x\narch=('any')\nsource=('Kbuild')\nsha256sums=('SKIP')\npackage() { :; }\n" "$1" "$2"
}
project() { # the AUR has r5.abc-2, and the package was just built at r5.abc
  rm -rf "$work/new" "$work/aur"
  mkdir "$work/new" "$work/aur"
  echo obj >"$work/new/Kbuild"
  cp "$work/new/Kbuild" "$work/aur/"
  pkgbuild "${1:-r5.abc}" 1 >"$work/new/PKGBUILD"
  pkgbuild r5.abc 2 >"$work/aur/PKGBUILD"
  touch "$work/aur/.SRCINFO" "$work/aur/.gitignore"
}
run() { "$here/linuwu_payload.sh" "$work/new" "$work/aur" >"$work/out"; }
says() { grep -qxF "$1" "$work/out"; }

project
run
expect "the same files are no change" says changed=false
project r6.def
run
expect "a new upstream commit alone is a change" says changed=true
expect "and starts at pkgrel 1" says version=r6.def-1

project
echo more >>"$work/new/Kbuild"
run
expect "another file's content is a change" says changed=true
expect "pkgrel goes up, or nobody would get it" says version=r5.abc-3
expect "the PKGBUILD has it" grep -qx pkgrel=3 "$work/new/PKGBUILD"
expect "and .SRCINFO too" grep -qx $'\tpkgrel = 3' "$work/new/.SRCINFO"

project r6.def
echo "# note" >>"$work/new/PKGBUILD"
run
expect "a change on a newer upstream commit starts at pkgrel 1" says version=r6.def-1

project
touch "$work/new/extra.patch"
run
expect "a new file is a change" says changed=true
project
touch "$work/aur/dropped.patch"
run
expect "a dropped file is a change" says changed=true

project r4.def
expect "a version lower than the AUR's is refused" bash -c '! "$1" "$2" "$3"' _ "$here/linuwu_payload.sh" "$work/new" "$work/aur"
sed -i 's/^pkgver=/epoch=1\n&/' "$work/new/PKGBUILD"
run
expect "unless epoch makes it higher" says changed=true

project 0
echo "# note" >>"$work/new/PKGBUILD"
expect "a package that wasn't built is refused" bash -c '! "$1" "$2" "$3"' _ "$here/linuwu_payload.sh" "$work/new" "$work/aur"

if ((fails)); then echo "$fails test(s) failed"; exit 1; fi
echo "all tests passed"
