#!/usr/bin/env bash
# Points the linuwu-sense-dkms-git PKGBUILD at upstream's latest commit, unless
# its _commit line ends in "# held". Changes only that line, and publishes
# nothing: aur-linuwu.yml builds the result and waits for the owner.
#
#   pin_linuwu.sh <package-dir>
set -euo pipefail

(($# == 1)) || { echo "usage: ${0##*/} <package-dir>" >&2; exit 2; }
file=$1/PKGBUILD
[[ "$(grep -cE '^_commit=[0-9a-f]{40}( # held)?$' "$file")" == 1 ]] ||
  { echo "$file needs one line _commit=<40 hex digits>, with \" # held\" after it to stay on that commit" >&2; exit 1; }
if grep -qE '^_commit=.* # held$' "$file"; then
  # The marker is for this repository only.
  sed -i -E 's/^(_commit=[0-9a-f]{40}) # held$/\1/' "$file"
  echo "held at $(sed -n 's/^_commit=//p' "$file")"
  exit 0
fi
url=$(sed -nE "s/^url='(.*)'$/\1/p" "$file")
latest=$(git ls-remote "$url.git" HEAD | cut -f1)
[[ $latest =~ ^[0-9a-f]{40}$ ]] || { echo "can't read the latest commit of $url" >&2; exit 1; }
sed -i "s/^_commit=.*/_commit=$latest/" "$file"
echo "pinned to $latest"
