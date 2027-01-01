#!/usr/bin/env bash
# Build the arch-sense AUR payload for a release. Must not run as root (makepkg).
#
#   prepare-aur-release.sh <tag> <tarball> <out-dir> [checkout]
#
# Points the PKGBUILD in [checkout] (default: this one) at <tarball>, the file
# release.yml attaches to the GitHub release, verifies every checksum for real, and
# writes the files the AUR repo needs plus a fresh .SRCINFO into <out-dir>.
# Downloads and publishes nothing.
set -euo pipefail

(($# >= 3)) || { echo "usage: ${0##*/} <tag> <tarball> <out-dir> [checkout]" >&2; exit 2; }
tag=$1
tarball=$2
out=$3

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=${4:-$here/../..}
src="$repo/packaging/aur/arch-sense"
version=${tag#v}
[[ $version =~ ^[0-9]+(\.[0-9]+)*$ ]] || { echo "tag does not look like vX.Y.Z: $tag" >&2; exit 1; }
[[ -f $tarball ]] || { echo "no such tarball: $tarball" >&2; exit 1; }

cargo_version=$(sed -n 's/^version = "\(.*\)"/\1/p' "$repo/Cargo.toml" | head -n1)
[[ $cargo_version == "$version" ]] ||
  { echo "Cargo.toml says $cargo_version but the tag says $version; refusing to publish a mismatch" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"
# Everything makepkg needs, but not the dev-only check script.
find "$src" -maxdepth 1 -type f ! -name check.sh ! -name .gitignore -exec cp {} "$out/" \;

sha=$(sha256sum "$tarball" | cut -d' ' -f1)
"$here/bump-pkgbuild.sh" "$version" "$sha" "$out/PKGBUILD"

# Verify all checksums (tarball and packaged files) against the real sources.
mkdir -p "$work/srcdest"
cp "$tarball" "$work/srcdest/arch-sense-$version.tar.gz"
(cd "$out" && SRCDEST="$work/srcdest" BUILDDIR="$work/build" makepkg --verifysource --nodeps --force)
(cd "$out" && makepkg --printsrcinfo >.SRCINFO)
grep -qx $'\tpkgver = '"$version" "$out/.SRCINFO" || { echo ".SRCINFO has the wrong pkgver" >&2; exit 1; }
if grep -qx $'\tsha256sums = SKIP' "$out/.SRCINFO"; then echo "the payload doesn't check the tarball" >&2; exit 1; fi
echo "AUR payload for arch-sense $version is in $out (tarball sha256 $sha)"
