#!/usr/bin/env bash
# Decides whether linuwu-sense-dkms-git has to go to the AUR. Publishes nothing,
# and needs makepkg, so it must not run as root.
#
#   linuwu_payload.sh <package-dir> <aur-checkout>
#
# <package-dir> holds the package's files after makepkg has written the current
# pkgver into the PKGBUILD. Prints changed=true when they differ from the AUR's,
# and changed=false otherwise. A newer upstream commit is a change, because the
# PKGBUILD names the commit (pin_linuwu.sh). For a change it also sets pkgrel and
# writes .SRCINFO. pkgrel goes up when the AUR already has this pkgver, and a
# lower version than the AUR's is refused, because nobody would get the change
# otherwise.
set -euo pipefail

(($# == 2)) || { echo "usage: ${0##*/} <package-dir> <aur-checkout>" >&2; exit 2; }
dir=$1
aur=$2

# The files a package consists of, apart from what makepkg writes.
files() { (cd "$1" && find . -maxdepth 1 -type f ! -name .SRCINFO ! -name .gitignore | LC_ALL=C sort); }
content() { # DIR FILE
  if [[ $2 == ./PKGBUILD ]]; then sed -E 's/^(pkgver|pkgrel)=.*/\1=/' "$1/$2"; else cat "$1/$2"; fi
}
full() { # DIR: epoch:pkgver
  local epoch
  epoch=$(field "$1" epoch)
  echo "${epoch:-0}:$(field "$1" pkgver)"
}
field() { sed -n "s/^$2=//p" "$1/PKGBUILD"; } # DIR NAME
same() {
  [[ -f $aur/PKGBUILD && "$(files "$dir")" == "$(files "$aur")" ]] || return 1
  local file
  while read -r file; do
    cmp -s <(content "$dir" "$file") <(content "$aur" "$file") || return 1
  done < <(files "$dir")
}

if same; then
  echo "changed=false"
  exit 0
fi
pkgver=$(field "$dir" pkgver)
[[ $pkgver =~ ^r[0-9]+\.[0-9a-f]+$ ]] || { echo "pkgver is '$pkgver': build the package first" >&2; exit 1; }
if [[ -f $aur/PKGBUILD && "$(vercmp "$(full "$dir")" "$(full "$aur")")" -lt 0 ]]; then
  echo "$(full "$dir") is lower than the AUR's $(full "$aur"), so nobody would get it. Upstream rewrote its history, or an older commit is held: raise epoch in the PKGBUILD." >&2
  exit 1
fi
pkgrel=1
if [[ -f $aur/PKGBUILD && "$(field "$aur" pkgver)" == "$pkgver" ]]; then pkgrel=$(($(field "$aur" pkgrel) + 1)); fi
sed -i "s/^pkgrel=.*/pkgrel=$pkgrel/" "$dir/PKGBUILD"
(cd "$dir" && makepkg --printsrcinfo >.SRCINFO)
echo "changed=true"
echo "version=$pkgver-$pkgrel"
