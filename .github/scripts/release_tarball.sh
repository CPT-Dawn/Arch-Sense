#!/usr/bin/env bash
# Writes the source tarball of the checked-out commit to <out-dir>, with its
# checksum. Run it in that checkout.
#
#   release_tarball.sh <tag> <out-dir>
#
# A published file never changes, and the AUR's checksum is the published file's.
# So a run that finishes an earlier release takes the tarball that is out. That is
# only right for the very commit the release was made from: a rehearsal
# (DRY_RUN=true) of any other commit under the same version packs that commit, and
# a real release of one is refused.
set -euo pipefail

(($# == 2)) || { echo "usage: ${0##*/} <tag> <out-dir>" >&2; exit 2; }
tag=$1
out=$2
name=arch-sense-${tag#v}.tar.gz

mkdir -p "$out"
commit=$(git rev-parse HEAD)
export TAG=$tag
# "gh release view" fails for a missing release as it does for a network error.
published=$(gh release list --exclude-drafts --limit 100 --json tagName --jq '.[] | select(.tagName == env.TAG).tagName')
assets=""
if [[ -n $published ]]; then assets=$(gh release view "$tag" --json assets --jq '.assets[].name'); fi

from=commit
if grep -qxF "$name" <<< "$assets"; then
  released=$(gh api "repos/${GITHUB_REPOSITORY:?}/commits/$tag" --jq .sha)
  if [[ $released == "$commit" ]]; then
    from=release
  elif [[ ${DRY_RUN:-} != true ]]; then
    echo "$tag is already released from $released, and this is $commit. Release it under a new version." >&2
    exit 1
  fi
fi
if [[ $from == release ]]; then
  gh release download "$tag" --pattern "$name" --dir "$out"
  echo "$name is the one published with $tag"
else
  git archive --prefix="Arch-Sense-${tag#v}/" HEAD | gzip -n > "$out/$name"
  echo "$name is made from $commit"
fi
cd "$out"
sha256sum "$name" | tee "$name.sha256"
