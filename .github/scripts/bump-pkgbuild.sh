#!/usr/bin/env bash
# Point an arch-sense PKGBUILD at a release.
#
#   bump-pkgbuild.sh <version|tag> <tarball-sha256> <PKGBUILD>
#
# Sets pkgver, resets pkgrel to 1, and sets the FIRST source and sha256sums entry
# to the tarball attached to that GitHub release (the packaged files that follow
# are local and checked by packaging/aur/arch-sense/check.sh). The checked-in
# PKGBUILD says SKIP there, since nobody can know the checksum before the release.
# An older release's PKGBUILD has a checksum and GitHub's own archive of the tag
# instead, and a release made from it gets the attached tarball too. Does nothing
# on bad input.
set -euo pipefail

(($# == 3)) || { echo "usage: ${0##*/} <version|tag> <tarball-sha256> <PKGBUILD>" >&2; exit 2; }
version=${1#v}
sha=$2
file=$3

[[ $version =~ ^[0-9]+(\.[0-9]+)*$ ]] || { echo "not a version: $1" >&2; exit 1; }
[[ $sha =~ ^[0-9a-f]{64}$ ]] || { echo "not a sha256: $sha" >&2; exit 1; }
[[ -f $file ]] || { echo "no such file: $file" >&2; exit 1; }
grep -qE "^sha256sums=\('(SKIP|[0-9a-f]{64})'" "$file" || { echo "no sha256sums=('<tarball>'... line in $file" >&2; exit 1; }
# shellcheck disable=SC2016 # the PKGBUILD expands these
source='"$pkgname-$pkgver.tar.gz::$url/releases/download/v$pkgver/$pkgname-$pkgver.tar.gz"'
# shellcheck disable=SC2016
grep -q '^  "\$pkgname-\$pkgver\.tar\.gz::' "$file" || { echo "no source line for the tarball in $file" >&2; exit 1; }

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
sed -E -e "s/^pkgver=.*/pkgver=$version/" \
    -e "s/^pkgrel=.*/pkgrel=1/" \
    -e "s|^  \"\\\$pkgname-\\\$pkgver\.tar\.gz::.*|  $source|" \
    -e "s/^sha256sums=\('(SKIP|[0-9a-f]{64})'/sha256sums=('$sha'/" "$file" >"$tmp"
cat "$tmp" >"$file"
