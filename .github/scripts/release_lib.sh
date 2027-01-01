# shellcheck shell=bash
# What security_release.sh and release_pr.sh share. Sourced, never run.
# What differs between repositories is in release_config.sh.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# What most repositories have. release_config.sh sets the ones that differ, and
# always AUR_PACKAGES: a forgotten one would pass for "no package to update".
MANIFEST=Cargo.toml   # has the version, and its Cargo.lock is beside it
OTHER_CRATES=()       # the Cargo.toml of crates that ship with a Cargo.lock of their own
OTHER_TARGET=""       # the platform those are built for
# The workflows whose checks main requires.
# shellcheck disable=SC2034 # bring_back.sh reads it
REQUIRED_WORKFLOWS=(ci.yml deny.yml)
# Where the owner reads how to release by hand.
# shellcheck disable=SC2034 # security_release.sh reads it
RELEASE_DOCS="CONTRIBUTING.md, Releases"
# Writes the version wherever else it is kept.
# shellcheck disable=SC2329 # release_config.sh may replace it
also_version() { :; } # DIR NEW
# Prints why a release has to wait for the owner's yes although it isn't a major
# version, and nothing when it hasn't. BASE is the last release, HEAD is main.
# It has to succeed either way: a failure holds the release.
# shellcheck disable=SC2329 # release_config.sh may replace it
ask_first() { :; } # BASE
# shellcheck source=release_config.sh
source "$here/release_config.sh"
# shellcheck disable=SC2034 # security_release.sh reads it
LOCK=${MANIFEST%.toml}.lock

# A runner has no git identity, and a merge needs one as much as a commit does.
# The address is the owner's public one, so only the name tells who wrote it.
export GIT_AUTHOR_NAME='github-actions[bot]' GIT_COMMITTER_NAME='github-actions[bot]'
export GIT_AUTHOR_EMAIL='ping@cptdawn.dev'
export GIT_COMMITTER_EMAIL=$GIT_AUTHOR_EMAIL

# In bash, a failure inside $(...) is ignored by default.
shopt -s inherit_errexit

REPO=${GITHUB_REPOSITORY:-CPT-Dawn/$APP}

die() { echo "::error::$*" >&2; exit 1; }

declare -p AUR_PACKAGES > /dev/null 2>&1 ||
  die "release_config.sh doesn't set AUR_PACKAGES. Name the AUR packages a release updates, or write AUR_PACKAGES=()."

# The newest vX.Y.Z tag. Pre-releases don't count.
latest_tag() {
  local tags
  tags=$(git tag --list 'v*' --sort=-v:refname) || die "can't list the tags"
  grep -m1 -Ex 'v[0-9]+\.[0-9]+\.[0-9]+' <<< "$tags" || true
}

# What the tag of a release says.
tag_message() { git for-each-ref --format='%(contents)' "refs/tags/$1" || die "can't read the tag $1"; } # TAG

# Whether the release TAG is an undo, after which nothing is released until the
# owner merges the release pull request.
undid_a_release() { # TAG
  local message
  message=$(tag_message "$1") || exit 1
  grep -q '^Undoes: ' <<< "$message"
}

# The day (in seconds) the release TAG was made.
made() { git for-each-ref --format='%(creatordate:unix)' "refs/tags/$1"; }

# An ordinary release goes out a week after the last one. Counted in days: the
# daily run comes a little before the hour at which it released a week ago.
due() { echo $((($(made "$1") / 86400 + 7) * 86400)); } # BASE

next_patch() { awk -F. '{ print $1 "." $2 "." $3 + 1 }' <<< "${1#v}"; }

# The version in DIR's Cargo.toml.
version_in() { sed -n '/^version = /{s/.*"\(.*\)".*/\1/p;q}' "$1/$MANIFEST"; }

older() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]; }

# A lockfile on stdin as sorted name@version lines.
locked() { awk -F'"' '/^name = / { name = $2 } /^version = / && name { print name "@" $2; name = "" }' | LC_ALL=C sort; }

# Lines on stdin as "a, b, c", each once.
listed() { LC_ALL=C sort -u | paste -sd, | sed 's/,/, /g'; }

# The part of a version Cargo may not change on its own: 1 in 1.4.2, 0.9 in 0.9.3.
compat() { awk -F. '{ if ($1 > 0) print $1; else if ($2 > 0) print "0." $2; else print "0.0." $3 }' <<< "${1%%[-+]*}"; }

# What DIR's packages are built from, as "crate vX.Y.Z" lines. Dev-dependencies
# and other platforms don't count.
shipped_crates() {
  local target crate
  {
    for target in x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu; do
      crates_of "$1/$SHIPPED_CRATE" "$target" || exit 1
    done
    for crate in "${OTHER_CRATES[@]}"; do
      [ -f "$1/$crate" ] || continue # an older release may not have it
      crates_of "$1/$crate" "$OTHER_TARGET" || exit 1
    done
  } | LC_ALL=C sort -u
}
crates_of() { # MANIFEST TARGET
  cargo tree --quiet --locked --manifest-path "$1" --edges normal,build \
    --target "$2" --prefix none | awk 'NF { print $1, $2 }'
}

# What a Cargo.toml says about what ships: all of it but the dev-dependencies,
# comments and blank lines. Workspace dependencies may be for tests alone, so
# those count through the crates that use them.
shipped_manifest() { # FILE
  local file root
  file=$(realpath "$1")
  awk '/^[[:space:]]*\[/ { off = /^[[:space:]]*\[((target\..*\.)?dev[-_]dependencies|workspace\.dependencies)(\.[^]]*)?\]/ }
    !off && !/^[[:space:]]*(#|$)/' "$file"
  root=$(cargo metadata --no-deps --format-version 1 --manifest-path "$file") || return
  jq -S '(.workspace_root + "/") as $root | [.packages[] | {name, dependencies: [.dependencies[]
    | select(.kind != "dev") | .path |= (. // "" | ltrimstr($root))]}]' <<< "$root"
}

# Whether HEAD would ship something that the release BASE doesn't.
ships_something_new() { # BASE
  local base=$1 path paths=(.) changed old now before file manifests
  for path in "${UNSHIPPED[@]}"; do paths+=(":(exclude,glob)$path" ":(exclude,glob)$path/**"); done
  changed=$(git diff --name-only "$base" HEAD -- "${paths[@]}") || die "can't compare main with $base"
  [ -n "$changed" ] || return 1
  if grep -qvE '(^|/)Cargo\.(lock|toml)$' <<< "$changed"; then return 0; fi
  # Only manifests and lockfiles moved, and they list more than what ships.
  old=$(mktemp -d)/$APP
  git worktree add --quiet --detach "$old" "$base" || die "can't check out $base"
  mapfile -t manifests < <(grep -E '(^|/)Cargo\.toml$' <<< "$changed")
  for file in "${manifests[@]}"; do
    # A crate that is new or gone.
    if [ ! -f "$old/$file" ] || [ ! -f "$file" ]; then git worktree remove --force "$old"; return 0; fi
    before=$(shipped_manifest "$old/$file") || die "can't read $file of $base"
    now=$(shipped_manifest "$file") || die "can't read $file"
    if [ "$before" != "$now" ]; then git worktree remove --force "$old"; return 0; fi
  done
  before=$(shipped_crates "$old") || die "can't list what $base ships"
  now=$(shipped_crates .) || die "can't list what main ships"
  git worktree remove --force "$old"
  [ "$before" != "$now" ]
}

# The version HEAD should be released as: a breaking change makes it a major
# release, a feature a minor one. Squashed commits are bullets in the message.
# Loose about spelling: a major version taken for a minor one reaches users.
next_version() { # BASE
  local messages subjects own=0
  # A bullet, a quote, markup or an emoji may come first.
  local mark='^[^[:alnum:]]*' colon='[[:space:]]*:'
  local type="$mark"'([^[:space:]]+[[:space:]]+)?[^[:alnum:]]*[[:alnum:]][[:alnum:]_/.-]*[[:space:]]*(\([^)]*\))?[[:space:]]*'
  messages=$(git log --format='%s%n%b' "$1..HEAD")
  subjects=$(git log --format=%s "$1..HEAD")
  also_major "$1" || own=$?
  [ "$own" -le 1 ] || die "also_major in release_config.sh failed (exit $own)"
  if [ "$own" = 0 ] || grep -qiE "$type!$colon" <<< "$messages" ||
    grep -qE "$mark"'BREAKING([^[:alnum:]]|$)' <<< "$messages" ||
    grep -qiE "$mark"'breaking([ -]changes?([^[:alnum:]]|$)|[*_]*[[:space:]]*(:|$))' <<< "$messages"; then
    awk -F. '{ print $1 + 1 ".0.0" }' <<< "${1#v}"
  elif grep -qiE "$mark"'feat[[:space:]]*(\([^)]*\))?[[:space:]]*:' <<< "$subjects"; then
    awk -F. '{ print $1 "." $2 + 1 ".0" }' <<< "${1#v}"
  else
    next_patch "$1"
  fi
}

# Whether NEW needs the owner's yes, coming from BASE.
is_major() { [ "${1%%.*}" != "$(cut -d. -f1 <<< "${2#v}")" ]; } # NEW BASE

# Sets ASKS to what ask_first says about the changes from BASE to HEAD, on one
# line, and ASKS_FAILED to true when it fails. Call it on a line of its own: after
# "if" or "||", bash would ignore a failure halfway through ask_first.
# shellcheck disable=SC2034 # the scripts that source this read both
asks() { # BASE
  local status
  set +e
  ASKS=$(set -e; ask_first "$1")
  status=$?
  set -e
  ASKS_FAILED=false
  if [ "$status" != 0 ]; then ASKS_FAILED=true; fi
  ASKS=$(awk 'NF { gsub(/[[:cntrl:]]/, " "); printf "%s%s", sep, $0; sep = ", " }' <<< "$ASKS")
}

# A release version, not 1.1.0-rc.1.
is_plain() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }

is_tagged() { git rev-parse --quiet --verify "refs/tags/v$1" > /dev/null; } # VERSION

# Who changed the release pull request by hand, or nothing. Told by the name: the
# owner commits with the same address as the scripts. A branch that outlived its
# pull request doesn't count.
changed_by_hand() {
  local author number
  git rev-parse --quiet --verify refs/remotes/origin/release-next > /dev/null || return 0
  number=$(own_pr release-next number)
  [ -n "$number" ] || return 0
  author=$(git log -1 --format=%an refs/remotes/origin/release-next)
  if [ "$author" != "$GIT_AUTHOR_NAME" ]; then echo "$author"; fi
}

# This repository's open pull request from BRANCH. A fork can have a branch of
# the same name. FIELD is number or url.
own_pr() { # BRANCH FIELD
  gh pr list --repo "$REPO" --head "$1" --state open --json "$2,isCrossRepository" \
    --jq "[.[] | select(.isCrossRepository | not)][0].$2 // empty"
}

# Where the release TAG hasn't arrived yet: GitHub, or an AUR package. Prints
# nothing once it is out everywhere.
missing_from() { # TAG
  local releases url="https://aur.archlinux.org/rpc/v5/info?" answer name have
  releases=$(gh release list --repo "$REPO" --exclude-drafts --limit 100 --json tagName --jq '.[].tagName') || die "can't list the releases"
  grep -qxF "$1" <<< "$releases" || echo "the GitHub release"
  [ "${#AUR_PACKAGES[@]}" -gt 0 ] || return 0
  for name in "${AUR_PACKAGES[@]}"; do url+="arg[]=$name&"; done
  answer=$(curl --globoff --fail --silent --show-error --retry 3 "${url%&}") || die "can't read the AUR"
  jq -e '.type == "multiinfo"' <<< "$answer" > /dev/null || die "the AUR didn't answer: $answer"
  for name in "${AUR_PACKAGES[@]}"; do
    have=$(jq -r --arg name "$name" '.results[] | select(.Name == $name).Version' <<< "$answer")
    have=${have#*:}
    if [ -z "$have" ] || older "${have%-*}" "${1#v}"; then echo "the AUR package $name"; fi
  done
}

# The updated crates that DIR's MANIFEST names itself, as "a 1.2.3" lines, and
# "indirect" for each of the others. The project's own crates, and those it names
# for tests alone, aren't updates.
updated() { # DIR BASE MANIFEST
  local dir=$1 base=$2 lock=${3%.toml}.lock about direct ours name version
  git cat-file -e "$base:$lock" 2> /dev/null || return 0 # the last release didn't have it
  about=$(cargo metadata --no-deps --format-version 1 --manifest-path "$dir/$3")
  direct=$(jq -r '.packages[].dependencies[] | select(.kind != "dev" and .path == null) | .name' <<< "$about")
  ours=$(jq -r '.packages[] | .name, (.dependencies[] | select(.kind == "dev") | .name)' <<< "$about")
  LC_ALL=C comm -13 <(git show "$base:$lock" | locked) <(locked < "$dir/$lock") |
    while IFS=@ read -r name version; do
      if grep -qxF "$name" <<< "$direct"; then
        echo "$name $version"
      elif ! grep -qxF "$name" <<< "$ours"; then
        echo indirect
      fi
    done
}

# Commits release NEW of everything in DIR, a checkout of main. $OUT/updates
# names the updated crates, and is empty when there are none.
prepare_release() { # DIR NEW BASE
  local dir=$1 new=$2 base=$3 updates manifest
  updates=$(for manifest in "$MANIFEST" "${OTHER_CRATES[@]}"; do updated "$dir" "$base" "$manifest"; done)
  if [ -n "$updates" ]; then
    updates=$(sed '/^indirect$/d' <<< "$updates" | listed)
    echo "${updates:-indirect ones only}"
  fi > "$OUT/updates"
  take_unreleased "$dir/CHANGELOG.md" > "$OUT/unreleased.md"
  (cd "$dir" && prepared_section "$new" "$OUT/unreleased.md" "$OUT/updates") > "$OUT/section.md"
  add_changelog "$dir" "$OUT/section.md" "$new" "${base#v}"
  set_version "$dir" "$new"
  git -C "$dir" -c commit.gpgsign=false commit --quiet --all --message "$(release_subject "$new")"
}

# set_version DIR NEW: Cargo.toml, Cargo.lock and the docs that name the version.
set_version() {
  local dir=$1 new=$2 old file
  old=$(version_in "$dir")
  sed -i "0,/^version = \"${old//./\\.}\"\$/s//version = \"$new\"/" "$dir/$MANIFEST"
  cargo update --quiet --workspace --manifest-path "$dir/$MANIFEST"
  for file in "${VERSIONED_DOCS[@]}"; do
    [[ -f "$dir/$file" ]] || continue # an older release may not have it
    sed -i -E "s/(^|[^0-9.])${old//./\\.}\b/\1$new/g" "$dir/$file"
  done
  also_version "$dir" "$new"
}

# The changelog section for VERSION, heading included.
changelog_section() { # FILE VERSION
  awk -v head="## [$2]" 'index($0, "## [") == 1 { on = index($0, head) == 1 } /^\[[^]]*\]: / { on = 0 } on' "$1"
}

# Drops blank lines from the start and the end of stdin.
trimmed() { sed '/./,$!d' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; }

# Takes what the changelog's Unreleased section says out of it, and prints it.
take_unreleased() { # FILE
  local file=$1
  awk '/^## \[?Unreleased\]?$/ { on = 1; next } /^## |^\[[^]]*\]: / { on = 0 } on' "$file" | trimmed
  awk -v keep="$KEEP_UNRELEASED" '
    /^## \[?Unreleased\]?$/ { on = 1; if (keep == "yes") print $0 "\n"; next }
    /^## |^\[[^]]*\]: / { on = 0 }
    !on' "$file" > "$file.new"
  mv "$file.new" "$file"
}

# Takes the lines of a released SECTION_FILE out of FILE's Unreleased section,
# and each heading that has nothing left under it.
drop_released() { # FILE SECTION_FILE
  awk -v section="$2" -v keep="$KEEP_UNRELEASED" '
    BEGIN { while ((getline line < section) > 0) released[line] = 1 }
    /^## \[?Unreleased\]?$/ { on = 1; gap = 0; part = ""; top = $0; if (keep == "yes") { print top; top = "" } next }
    on && /^## |^\[[^]]*\]: / { if (top == "") print ""; on = 0 }
    !on { print; next }
    /^#/ { part = $0; next }
    !NF { gap = 1; next }
    $0 in released { next }
    {
      if (top != "") { print top; top = ""; gap = 1 }
      if (part != "") { print "\n" part "\n"; part = "" } else if (gap) print ""
      gap = 0
      print
    }' "$1" > "$1.new"
  mv "$1.new" "$1"
}

# add_changelog DIR SECTION_FILE NEW PREVIOUS: puts the section above the
# previous release's, and adds the link this changelog keeps per version.
add_changelog() {
  local log=$1/CHANGELOG.md section=$2 new=$3 previous=$4
  grep -qF "## [$previous]" "$log" || die "$log has no section for $previous"
  trimmed < "$section" > "$section.trimmed"
  awk -v section="$section.trimmed" -v before="## [$previous]" '
    index($0, before) == 1 && !done {
      while ((getline line < section) > 0) print line
      print ""
      done = 1
    }
    { print }' "$log" > "$log.new"
  mv "$log.new" "$log"
  link_changelog "$log" "$new" "$previous"
}
