#!/usr/bin/env bash
# Plans an automatic release (docs: RELEASE_DOCS in release_lib.sh). Publishes nothing.
#
#   security_release.sh plan             is a release due? Then commit it
#   security_release.sh undo v1.2.3      commit 1.2.3 again as a newer version
#   security_release.sh carry SHA        push the release commit to the branch
#                                        security-release, for the other jobs
#   security_release.sh may-publish v1.2.4 SHA   fails when that release is no
#                                        longer the next one (a late re-run)
#   security_release.sh may-replace DIR 1.2.4   fails when the AUR package
#                                        checked out in DIR is newer than that
#   security_release.sh merge-back v1.2.4   on main: record a release made here
#
# plan takes the first of these that applies:
#   1. The last release has a known vulnerability and main has the fix. The
#      release is the last one plus main's versions of the crates RustSec flags,
#      and nothing else that is unreleased on main. It never waits for main.
#   2. The last release is tagged but isn't on GitHub and the AUR yet, because
#      its run died. The same commit goes through again.
#   3. The last release isn't part of main yet. Only the merge is left to do.
#   4. main has a version that isn't tagged: the owner merged the release pull
#      request. main is released as it is, unless ask_first has a reason that the
#      pull request didn't show.
#   5. Something that ships has changed, and the last release is a week old (or
#      NOW is true). All of main is released, unless that is a major version
#      or ask_first in release_config.sh has a reason: those wait for the owner
#      to merge the release pull request. A fix for a vulnerability in one of
#      OTHER_CRATES goes out like this too, the same day.
#
# plan and undo work in a worktree and write to OUT: notes.md and tag.txt. They
# print key=value lines for GITHUB_OUTPUT:
#   action   release, merge-back (the release is out, but not part of main), hold
#            (a person is needed: see reason) or none
#   kind     security, ordinary or undo
#   finish   true for a release that was tagged before
#   base     the last release
#   version, tag, sha   the release, when there is one
set -euo pipefail
# shellcheck source=release_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/release_lib.sh"

OUT=${OUT:-$(mktemp -d)}
RUN_URL=${RUN_URL:-https://github.com/$REPO/actions}
NOW=${NOW:-false}
MAX_PER_WEEK=3
MERGE_IT="Merge the release pull request"

BASE_TREE="" # the last release, checked out
FOUND=""     # its vulnerabilities, before anything in it is changed
ON_MAIN=""   # main's, when it has any
ELSEWHERE="" # those of its crates with a lockfile of their own (OTHER_CRATES)
URGENT=""    # why a fix that main has can't be released on its own
OPEN=""      # what main still has, once it may be released
FIXED=false  # whether main fixes one of ELSEWHERE, which takes all of main
WHY=""       # why try_fix left a crate as it was

say() { echo "$*" >&2; }
finish() { # ACTION REASON
  local reason=$2
  if [ "$1" = hold ] && [ -n "$FOUND$ELSEWHERE" ]; then
    reason="the last release has a known vulnerability ($(printf '%s\n' "$FOUND" "$ELSEWHERE" | awk -F'\t' 'NF { print $3 " in " $1 " " $2 }' | listed)). $2"
  fi
  say "$1: $reason"
  printf 'action=%s\nreason=%s\n' "$1" "$reason"
  exit 0
}

# Vulnerabilities in what DIR's packages ship, one per line, tab separated:
# crate, version, advisory, title. Dev-dependencies and other platforms don't
# count, nor do advisories that are only notices (unmaintained, yanked, unsound).
# main's deny.toml decides what is ignored.
vulnerabilities() { audit "$1/$SHIPPED_CRATE" x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu; }
# The same for the crates with a lockfile of their own. An older release may not have them.
vulnerabilities_elsewhere() { # DIR
  local crate
  for crate in "${OTHER_CRATES[@]}"; do
    if [ -f "$1/$crate" ]; then audit "$1/$crate" "$OTHER_TARGET"; fi
  done
}
audit() { # MANIFEST TARGET...
  local manifest=$1 log status=0 targets
  targets=("${@:2}")
  log=$(mktemp)
  cargo deny --config deny.toml --manifest-path "$manifest" --exclude-dev "${targets[@]/#/--target=}" \
    --format json check advisories 2> "$log" > /dev/null || status=$?
  # Without its summary line, the audit didn't run to the end.
  if ! jq -eRn '[inputs | fromjson? | select(.type == "summary")] | length > 0' "$log" > /dev/null; then
    cat "$log" >&2
    die "the audit of $manifest failed (exit $status)"
  fi
  jq -rR 'fromjson? | select(.type == "diagnostic" and .fields.code == "vulnerability")
    | [.fields.graphs[0].Krate.name, .fields.graphs[0].Krate.version, .fields.advisory.id,
       (.fields.advisory.title | gsub("[`@<>|*_\\[\\]\\\\[:cntrl:]]"; ""))] | @tsv' "$log" | LC_ALL=C sort -u
}

# The version LOCKFILE has of NAME that Cargo could move OLD to.
version_in_lock() { # LOCKFILE NAME OLD
  local have
  while read -r have; do
    if [ "$(compat "$have")" = "$(compat "$3")" ]; then echo "$have"; return; fi
  done < <(locked < "$1" | sed -n "s/^$2@//p" | sort -rV)
}
version_on_main() { version_in_lock "$LOCK" "$1" "$2"; } # NAME OLD

commit_in() { # DIR MESSAGE
  git -C "$1" -c commit.gpgsign=false commit --quiet --all --message "$2"
}

# A release keeps its own code but takes main's workflow files: GITHUB_TOKEN may
# only push ones that a branch has, and an older release's are on none. No
# package contains them.
workflows_from_main() { # TREE
  local main
  main=$(git rev-parse HEAD)
  git -C "$1" rm -r --quiet --ignore-unmatch .github/workflows
  git -C "$1" checkout --quiet "$main" -- .github/workflows
}

# A release from before the changelog had its present form takes main's, without
# what is unreleased.
give_changelog() { # TREE RELEASED
  if grep -qF "## [$2]" "$1/CHANGELOG.md" 2> /dev/null; then return 0; fi
  git show HEAD:CHANGELOG.md > "$1/CHANGELOG.md"
  take_unreleased "$1/CHANGELOG.md" > /dev/null
  git -C "$1" add CHANGELOG.md
}

# Bumps the version in TREE, writes its changelog section and commits both.
release_commit() { # TREE NEW PREVIOUS
  local tree=$1 new=$2 previous=$3
  set_version "$tree" "$new"
  (cd "$tree" && automatic_section "$new" "$OUT/fixes.tsv") > "$OUT/section.md"
  [ -s "$OUT/section.md" ] || die "the changelog section is empty"
  give_changelog "$tree" "$previous"
  add_changelog "$tree" "$OUT/section.md" "$new" "$previous"
  cargo metadata --locked --format-version 1 --manifest-path "$tree/$MANIFEST" > /dev/null
  commit_in "$tree" "$(release_subject "$new")"
  describe "$tree" "$new"
}

# Writes the tag's message and the end of the notes for the release NEW that is
# TREE's commit, and prints the outputs.
describe() { # TREE NEW
  local tree=$1 new=$2
  {
    echo "$APP $new"
    echo
    echo "Released automatically by GitHub Actions. Not signed by the maintainer."
    echo
    cat "$OUT/trailers"
    echo "Run: $RUN_URL"
  } > "$OUT/tag.txt"
  cat >> "$OUT/notes.md" <<NOTES

It was built, tested and installed on a clean Arch system by [this run]($RUN_URL). Its tag isn't signed: GitHub's build attestation takes that place. To check that a download came from this repository's release workflow:

\`\`\`sh
gh attestation verify FILE --repo $REPO --signer-workflow $REPO/.github/workflows/$BUILD_WORKFLOW --source-ref refs/heads/main
\`\`\`
NOTES
  printf 'version=%s\ntag=v%s\nsha=%s\n' "$new" "$new" "$(git -C "$tree" rev-parse HEAD)"
}

# The notes of an ordinary release: its changelog section without the heading.
ordinary_notes() { # DIR NEW
  changelog_section "$1/CHANGELOG.md" "$2" | tail -n +2 | trimmed > "$OUT/notes.md"
  [ -s "$OUT/notes.md" ] || finish hold "the changelog on main has no section for $2. Add it, and $2 releases itself."
  : > "$OUT/trailers"
}

# The commit that gave main its version.
version_commit() { git log -1 --first-parent --format=%H -G'^version = ' -- "$MANIFEST"; }

# Whether COMMIT is a release pull request that the owner merged. Only GitHub's
# own record counts, not what a commit says. Sets MERGED_HEAD to its last commit.
owner_merged() { # COMMIT
  local commit=$1 number by merged
  number=$(gh api "repos/$REPO/commits/$commit/pulls" --jq '[.[] | select(.merged_at != null and .head.ref == "release-next" and .head.repo.full_name == .base.repo.full_name)][0].number // empty') ||
    die "can't read which pull request $commit came from"
  [ -n "$number" ] || return 1
  merged=$(gh api "repos/$REPO/pulls/$number" --jq '"\(.merged_by.login) \(.head.sha)"') || die "can't read who merged #$number"
  read -r by MERGED_HEAD <<< "$merged"
  [ "$by" = "${REPO%%/*}" ]
}

# Holds the release when main's dependencies are worse than the last release's.
audit_main() { # BASE
  local has worse crate
  has=$(vulnerabilities . && vulnerabilities_elsewhere .)
  OPEN=$(awk -F'\t' 'NF { print $3 " in " $1 " " $2 }' <<< "$has" | listed)
  worse=$(LC_ALL=C comm -13 <(printf '%s\n' "$FOUND" "$ELSEWHERE" | cut -f1,3 | LC_ALL=C sort -u) <(cut -f1,3 <<< "$has" | LC_ALL=C sort -u) | tr '\t' ' ' | paste -sd',')
  [ -z "$worse" ] || finish hold "main has a vulnerability that $1 doesn't: $worse."
  for crate in "$SHIPPED_CRATE" "${OTHER_CRATES[@]}"; do
    cargo deny --config deny.toml --manifest-path "$crate" check bans licenses sources >&2 ||
      finish hold "cargo-deny refuses main's dependencies (bans, licenses or sources)."
  done
}

# A run that died after the tag leaves a release that not everybody gets. The
# same commit goes through every step again: each skips what is done already.
finish_release() { # BASE
  local base=$1 missing message kind=ordinary tree
  missing=$(missing_from "$base" | listed)
  [ -n "$missing" ] || return 0
  message=$(tag_message "$base")
  grep -q '^Released automatically' <<< "$message" ||
    finish hold "$base was tagged by hand but never reached $missing. Publish it ($RELEASE_DOCS)."
  if grep -q '^Fixes: ' <<< "$message"; then kind=security; fi
  if grep -q '^Undoes: ' <<< "$message"; then kind=undo; fi
  tree=$(mktemp -d)/$APP
  git worktree add --quiet --detach "$tree" "$base"
  ordinary_notes "$tree" "${base#v}"
  printf 'kind=%s\nfinish=true\n' "$kind"
  describe "$tree" "${base#v}"
  finish release "$base is tagged but never reached $missing"
}

# The same as asks, in plan: a rule that fails holds the release.
must_ask() { # BASE
  asks "$1"
  [ "$ASKS_FAILED" = false ] || finish hold "ask_first in release_config.sh failed, so nobody knows whether this release needs the owner's yes. Fix it."
}

# Holds main's version NEW, which ask_first has a reason (ASKS) for, unless the
# owner merged a release pull request that showed them all of it.
check_yes() { # NEW COMMIT
  local new=$1 seen by_hand="Release it by hand ($RELEASE_DOCS)."
  owner_merged "$2" || finish hold "$new waits for the owner's yes ($ASKS), and it didn't reach main through a release pull request that the owner merged. $by_hand"
  # The commit of main that the pull request was written for. Looked for in what
  # main was before the merge: a merge commit brings the branch's own along.
  seen=$(gh api "repos/$REPO/commits/$MERGED_HEAD" --jq '.parents[0].sha') || die "can't read what the release pull request was written for"
  git merge-base --is-ancestor "$seen" "$2^" 2> /dev/null ||
    finish hold "$new waits for the owner's yes ($ASKS), and its release pull request was changed by hand, so it may not have shown that. $by_hand"
  must_ask "$seen"
  [ -z "$ASKS" ] || finish hold "$new has changes that need the owner's yes ($ASKS), and they came after its release pull request was written. $by_hand"
}

# main has a version that isn't tagged yet: release that commit.
release_main() { # BASE
  local base=$1 new needed commit
  new=$(version_in .)
  is_plain "$new" || finish hold "main is at $new, which isn't a plain version like 1.2.3. Nothing else on main is released until it is."
  older "${base#v}" "$new" || finish hold "main is at $new although $base is out. Give it a newer version."
  commit=$(version_commit)
  if undid_a_release "$base" && ! git merge-base --is-ancestor "$base" "$commit^"; then
    finish hold "$base undid a release after main got the version $new, so automatic releases are paused. Release it by hand once main no longer has what was bad ($RELEASE_DOCS)."
  fi
  needed=$(next_version "$base")
  if is_major "$new" "$base"; then
    owner_merged "$commit" || finish hold "$new is a major version, and it didn't reach main through a release pull request that the owner merged. Release it by hand ($RELEASE_DOCS)."
  elif is_major "$needed" "$base"; then
    finish hold "main is at $new, but it has a breaking change since $base. Give it a major version and release it by hand ($RELEASE_DOCS)."
  fi
  must_ask "$base"
  if [ -n "$ASKS" ]; then check_yes "$new" "$commit"; fi
  audit_main "$base"
  ordinary_notes . "$new"
  echo "kind=ordinary"
  describe . "$new"
  finish release "$new is on main and isn't released yet"
}

# Releases all of main, when it is time. A fix that can't be released on its own
# (URGENT) doesn't wait for the week to end.
release_ordinary() { # BASE
  local base=$1 new tree author waits=""
  ships_something_new "$base" || finish none "nothing that ships has changed since $base"
  new=$(next_version "$base")
  if undid_a_release "$base"; then
    finish hold "$base undid a release, so automatic releases are paused. $MERGE_IT to start them again with $new, once main no longer has what was bad."
  fi
  must_ask "$base"
  if is_major "$new" "$base"; then
    waits="is a major version"
  elif [ -n "$ASKS" ]; then
    waits="needs the owner's yes ($ASKS)"
  fi
  author=$(changed_by_hand)
  if [ -n "$waits" ]; then
    if [ -n "$author" ]; then
      finish hold "${URGENT:+$URGENT }$new $waits, and $author has changed the release pull request by hand, so it may not show that. Delete its branch release-next to have it written anew."
    fi
    if [ -n "$URGENT" ] || [ "$FIXED" = true ]; then
      finish hold "${URGENT:+$URGENT }The fix is in $new, which $waits. $MERGE_IT to release it."
    fi
    finish none "$new $waits and waits for the owner to merge the release pull request"
  fi
  if [ -z "$URGENT" ] && [ "$NOW" != true ] && [ "$(date +%s)" -lt "$(due "$base")" ]; then
    finish none "$new waits until $base is a week old, on $(date -u -d "@$(due "$base")" +%F)"
  fi
  if too_many; then finish hold "$TOO_MANY"; fi
  if [ -n "$author" ]; then
    finish hold "$author has changed the release pull request by hand. $MERGE_IT to release $new as it says there, or delete its branch release-next."
  fi
  audit_main "$base"

  tree=$(mktemp -d)/$APP
  git worktree add --quiet --detach "$tree" HEAD
  prepare_release "$tree" "$new" "$base"
  ordinary_notes "$tree" "$new"
  if [ -n "$OPEN" ] && { [ -n "$URGENT" ] || [ "$FIXED" = true ]; }; then still_open "$OPEN" >> "$OUT/notes.md"; fi
  echo "kind=ordinary"
  describe "$tree" "$new"
  finish release "$new has what changed since $base"
}

# Whether the AUR has had enough releases for a week.
TOO_MANY="there were already $MAX_PER_WEEK or more automatic releases in the last 7 days."
too_many() {
  local recent
  recent=$(git for-each-ref --format='%(creatordate:unix) %(contents)' 'refs/tags/v*' |
    awk -v since="$(($(date +%s) - 7 * 86400))" '/^[0-9]+ / { day = $1 } /^Released automatically/ && day > since { n++ } END { print n + 0 }') || die "can't count the releases of the last week"
  [ "$recent" -ge "$MAX_PER_WEEK" ]
}

plan() {
  local base version crate
  # A wrong name would otherwise pass for a crate that the last release lacks.
  for crate in "$MANIFEST" "$SHIPPED_CRATE" "${OTHER_CRATES[@]}"; do
    [ -f "$crate" ] || die "release_config.sh names $crate, which isn't there"
  done
  base=$(latest_tag)
  [ -n "$base" ] || finish none "nothing has been released yet"
  echo "base=$base"
  BASE_TREE=$(mktemp -d)/$APP
  git worktree add --quiet --detach "$BASE_TREE" "$base"
  FOUND=$(vulnerabilities "$BASE_TREE")

  if [ -n "$FOUND" ]; then
    say "$base ships:"; say "$FOUND"
    ON_MAIN=$(vulnerabilities .)
    if ! undid_a_release "$base"; then release_fix "$base"; fi
  fi
  ELSEWHERE=$(vulnerabilities_elsewhere "$BASE_TREE")
  if fixed_elsewhere; then FIXED=true NOW=true; fi
  finish_release "$base"
  if ! git merge-base --is-ancestor "$base" HEAD; then
    printf 'version=%s\ntag=%s\n' "${base#v}" "$base"
    finish merge-back "$base isn't part of main yet"
  fi
  version=$(version_in .)
  if [ "v$version" != "$base" ]; then release_main "$base"; fi
  release_ordinary "$base"
}

# Whether main fixes a vulnerability in a crate with a lockfile of its own. Such
# a fix only goes out with all of main, and it doesn't wait for the week to end.
fixed_elsewhere() {
  local has fixed
  [ -n "$ELSEWHERE" ] || return 1
  has=$(vulnerabilities_elsewhere .) || die "can't audit main"
  fixed=$(fixed_between "$ELSEWHERE" "$has") || die "can't compare main's vulnerabilities"
  [ -n "$fixed" ] || return 1
  say "main fixes:"; say "$fixed"
}

# "crate, versions Cargo sees as one, advisory" for each vulnerability on stdin:
# the same one before and after an update.
flaws() {
  local crate version id _
  while IFS=$'\t' read -r crate version id _; do
    if [ -n "$crate" ]; then printf '%s\t%s\t%s\n' "$crate" "$(compat "$version")" "$id"; fi
  done | LC_ALL=C sort -u
}

# What BEFORE has and AFTER has less of, as "crate, advisory" lines. Both are
# lists of vulnerabilities. Another version with the same one fixes nothing.
fixed_between() { # BEFORE AFTER
  awk -F'\t' '
    after { left[$1 "\t" $3]++; next }
    { had[$1 "\t" $3]++ }
    END { for (flaw in had) if (left[flaw] + 0 < had[flaw]) print flaw }' \
    <(flaws <<< "$1") after=1 <(flaws <<< "$2") | LC_ALL=C sort
}

# Moves CRATE, flagged at version OLD, to the version main has. On return WHY is
# empty, or says why the crate had to stay as it was. Then URGENT is set too if
# releasing all of main would fix it.
try_fix() { # TREE BASE CRATE OLD
  local tree=$1 base=$2 crate=$3 old=$4 new stray before left own fixed
  WHY=""
  own=$(flaws <<< "$FOUND" | awk -F'\t' -v crate="$crate" -v part="$(compat "$old")" '$1 == crate && $2 "" == part')
  before=$(mktemp)
  cp "$tree/$LOCK" "$before"
  new=$(version_on_main "$crate" "$old")
  if [ -z "$new" ] || ! older "$old" "$new"; then
    WHY="needs more than a new lockfile version"
  elif ! cargo update --quiet --manifest-path "$tree/$MANIFEST" -p "$crate@$old" --precise "$new"; then
    WHY="can't move to $new without other changes"
  else
    # Companions come along (zbus brings zbus_macros). Each must be a version
    # main has too, so nothing ships that main never tested.
    while read -r stray; do
      new=$(version_on_main "${stray%@*}" "${stray#*@}")
      [ -n "$new" ] && cargo update --quiet --manifest-path "$tree/$MANIFEST" -p "$stray" --precise "$new" || true
    done < <(strays "$tree" "$base")
    stray=$(strays "$tree" "$base" | paste -sd' ')
    left=$(vulnerabilities "$tree" | flaws)
    if [ -n "$stray" ]; then
      WHY="would bring versions main never tested ($stray)"
    elif [ -n "$(LC_ALL=C comm -13 <(flaws <<< "$FOUND") <(echo "$left"))" ]; then
      WHY="has another vulnerability in main's version"
    elif [ "$(LC_ALL=C comm -12 <(echo "$own") <(echo "$left"))" = "$own" ]; then
      WHY="has the same vulnerability in main's version"
    fi
  fi
  if [ -z "$WHY" ]; then return 0; fi
  cp "$before" "$tree/$LOCK"
  # What main ships decides, not its lockfile: that also has what only the tests
  # use, and a fix can be an older version or none at all.
  fixed=$(LC_ALL=C comm -12 <(cut -f1,3 <<< "$own" | LC_ALL=C sort) <(fixed_between "$FOUND" "$ON_MAIN"))
  if [ -z "$fixed" ]; then WHY="has no fix on main yet"; return 0; fi
  # cargo fails in the same way when it can't read crates.io, and that is no
  # reason to release all of main.
  cargo update --quiet --dry-run --manifest-path "$tree/$MANIFEST" -p "$crate@$old" || die "can't look for updates of $crate"
  URGENT+="${URGENT:+ }$crate $old $WHY."
}

# Releases the last release with only its vulnerable crates updated: each one
# that main has a fix for, whatever the others need. Returns when there is none,
# or when the fix can't go out like that (URGENT).
release_fix() { # BASE
  local base=$1 tree=$BASE_TREE left crate old id title new open="" along
  while read -r crate old; do
    # An earlier crate may have brought this one along.
    grep -qxF "$crate@$old" <<< "$(locked < "$tree/$LOCK")" || continue
    try_fix "$tree" "$base" "$crate" "$old"
    if [ -n "$WHY" ]; then say "$crate $old $WHY"; fi
  done < <(cut -f1,2 <<< "$FOUND" | tr '\t' ' ' | sort -u)

  left=$(vulnerabilities "$tree" | flaws)
  : > "$OUT/fixes.tsv"
  while IFS=$'\t' read -r crate old id title; do
    new=$(version_in_lock "$tree/$LOCK" "$crate" "$old")
    if grep -qxF "$crate"$'\t'"$(compat "$old")"$'\t'"$id" <<< "$left"; then
      open+="$id in $crate $new"$'\n'
      continue
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$title" "$crate" "$old" "${new:-none}" >> "$OUT/fixes.tsv"
  done <<< "$FOUND"
  [ -s "$OUT/fixes.tsv" ] || return 0
  open=$(sed '/^$/d' <<< "$open" | listed)
  [ "$(git -C "$tree" diff --name-only)" = "$LOCK" ] || die "the update changed more than $LOCK"
  if too_many; then URGENT=$TOO_MANY; return 0; fi
  # What else the lockfile has that the last release's hadn't.
  along=$(LC_ALL=C comm -13 <({ git show "$base:$LOCK" | locked; awk -F'\t' '{ print $3 "@" $5 }' "$OUT/fixes.tsv"; } | LC_ALL=C sort -u) \
    <(locked < "$tree/$LOCK") | tr @ ' ' | listed)

  workflows_from_main "$tree"
  commit_in "$tree" "fix(deps): update $(cut -f3 "$OUT/fixes.tsv" | listed) for $(cut -f1 "$OUT/fixes.tsv" | listed)

$(cut -f1,2 "$OUT/fixes.tsv" | sed 's/\t/: /')"
  {
    echo "Fixes: $(cut -f1 "$OUT/fixes.tsv" | sort -u | paste -sd' ')"
    if [ -n "$open" ]; then echo "Stays open: $open"; fi
  } > "$OUT/trailers"
  {
    echo "**Automatic security release.** This is ${base#v} with only these packages updated. Nothing else that is unreleased on \`main\` is in it."
    echo
    echo "| Package | Update | Fixes |"
    echo "| --- | --- | --- |"
    awk -F'\t' '{ printf "| %s | %s → %s | [%s](https://rustsec.org/advisories/%s.html): %s |\n", $3, $4, $5, $1, $1, $2 }' "$OUT/fixes.tsv"
    if [ -n "$along" ]; then
      echo
      echo "These came along with them: $along."
    fi
    if [ -n "$open" ]; then still_open "$open"; fi
  } > "$OUT/notes.md"
  echo "kind=security"
  release_commit "$tree" "$(next_patch "$base")" "${base#v}"
  finish release "$base ships $(cut -f1 "$OUT/fixes.tsv" | sort -u | paste -sd' '), fixed on main${open:+; still open: $open}"
}

# The part of the notes that names what a security release doesn't fix.
still_open() { printf '\n**Still open:** %s. This version has it as much as the last one.\n' "$1"; }

# Versions in TREE's lockfile that are neither in the release BASE nor on main.
strays() { # TREE BASE
  locked < "$1/$LOCK" |
    LC_ALL=C comm -23 - <(git show "$2:$LOCK" | locked) |
    LC_ALL=C comm -23 - <(locked < "$LOCK")
}

undo() {
  local good=$1 bad tree new
  bad=$(latest_tag)
  [[ "$good" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "'$good' doesn't look like v1.2.3"
  git rev-parse --quiet --verify "refs/tags/$good" > /dev/null || die "there is no release $good"
  older "${good#v}" "${bad#v}" || die "$good isn't older than $bad"
  tree=$(mktemp -d)/$APP
  git worktree add --quiet --detach "$tree" "$good"
  echo "base=$good"
  # Every release so far stays listed. give_changelog helps one that has no list.
  git -C "$tree" rm --quiet --ignore-unmatch CHANGELOG.md
  if git cat-file -e "$bad:CHANGELOG.md" 2> /dev/null; then git -C "$tree" checkout --quiet "$bad" -- CHANGELOG.md; fi
  workflows_from_main "$tree"
  commit_in "$tree" "fix: ship ${good#v} again in place of ${bad#v}"
  : > "$OUT/fixes.tsv"
  GOOD=${good#v} BAD=${bad#v}
  export GOOD BAD
  echo "Undoes: $bad" > "$OUT/trailers"
  echo "**${bad#v} is withdrawn.** This is ${good#v} again under a newer version, so that updates move you back to it. Any security fix that came with ${bad#v} is gone until the next release." > "$OUT/notes.md"
  new=$(next_patch "$bad")
  echo "kind=undo"
  release_commit "$tree" "$new" "${bad#v}"
  finish release "$good ships again in place of $bad"
}

# The other jobs check the commit out by its SHA, so something on GitHub has to
# hold it. A release that is being finished has its tag. Pushing that commit to a
# branch again could be refused, when main's workflow files have changed since.
carry() { # SHA
  if [ -n "$(git tag --points-at "$1")" ]; then say "a tag holds $1"; return 0; fi
  git push --force origin "$1:refs/heads/security-release"
}

# Releases don't overlap, but an old run can be started again after a newer one.
may_publish() { # TAG SHA
  local tag=$1 sha=$2 newest have
  newest=$(latest_tag)
  if [ -n "$newest" ] && older "${tag#v}" "${newest#v}"; then die "$newest is out, so $tag would take users back. Nothing was published."; fi
  if have=$(git rev-parse --quiet --verify "refs/tags/$tag^{commit}") && [ "$have" != "$sha" ]; then
    die "$tag is already another commit ($have). Nothing was published."
  fi
}

# Starting an old run again must not take AUR users back either. A package that
# has never been published has no PKGBUILD yet.
may_replace() { # DIR NEW
  local have
  git -C "$1" rev-parse --git-dir > /dev/null || die "$1 isn't a checkout of an AUR package"
  git -C "$1" rev-parse --quiet --verify HEAD:PKGBUILD > /dev/null || return 0
  have=$(git -C "$1" show HEAD:PKGBUILD | awk -F= '/^pkgver=/ { gsub(/ /, "", $2); print $2 }')
  if older "$2" "$have"; then die "the AUR already has $have, which is newer than $2."; fi
}

# Gives up main's version VERSION, which is merged but not released: its
# changelog section is unreleased again.
unprepare() { # VERSION
  awk -v head="## [$1]" -v link="[$1]: " '
    index($0, link) == 1 { next }
    /^## \[?Unreleased\]?$/ { open = 1 }
    index($0, head) == 1 { if (!open) print "## Unreleased"; next }
    { print }' CHANGELOG.md > CHANGELOG.md.new
  mv CHANGELOG.md.new CHANGELOG.md
}

# On a checkout of main: makes the tag part of main's history, so that git
# describe, git-cliff and the next version all know about it. main's own code
# and lockfile stay as they are; only the version and the changelog change.
merge_back() {
  local tag=$1 new=${1#v} mine message version previous section
  if git merge-base --is-ancestor "$tag" HEAD; then say "$tag is part of main already"; return; fi
  mine=$(version_in .)
  message=$(tag_message "$tag")
  git merge --quiet --strategy ours --no-ff --no-commit "$tag"
  # A version that was merged on main but not released gives way to a security
  # release of the same number, and to any undo: what it has is offered again.
  if { ! is_tagged "$mine" && grep -q '^Undoes: ' <<< "$message"; } ||
    { [ "$mine" = "$new" ] && grep -qE '^(Fixes|Undoes): ' <<< "$message"; }; then
    unprepare "$mine"
    set_version . "$new"
  elif older "$mine" "$new"; then
    set_version . "$new"
  fi
  # Also the releases before this one that never came back.
  section=$(mktemp)
  while read -r version; do
    if ! is_tagged "$version" || grep -qF "## [$version]" CHANGELOG.md; then continue; fi
    previous=""
    while read -r previous; do
      if older "$previous" "$version"; then break; fi
    done < <(sed -n 's/^## \[\([0-9][^]]*\)\].*/\1/p' CHANGELOG.md)
    changelog_section <(git show "$tag:CHANGELOG.md") "$version" > "$section"
    add_changelog . "$section" "$version" "$previous"
    drop_released CHANGELOG.md "$section"
  done < <(git show "$tag:CHANGELOG.md" | sed -n 's/^## \[\([0-9][^]]*\)\].*/\1/p' | sort -V)
  grep -qF "## [$new]" CHANGELOG.md || die "$tag has no changelog section"
  changelog_section <(git show "$tag:CHANGELOG.md") "$new" > "$section"
  drop_released CHANGELOG.md "$section"
  git add --all
  commit_in . "chore(release): bring $tag back to main"
}

case "${1:-}" in
  plan) plan ;;
  undo) undo "${2:?a tag}" ;;
  carry) carry "${2:?a commit}" ;;
  may-publish) may_publish "${2:?a tag}" "${3:?a commit}" ;;
  may-replace) may_replace "${2:?a checkout of the AUR package}" "${3:?a version}" ;;
  merge-back) merge_back "${2:?a tag}" ;;
  *) sed -n '2,/^set -euo/s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
