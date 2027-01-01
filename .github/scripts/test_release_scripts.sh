#!/usr/bin/env bash
# Tests the release scripts on a scratch project: what gets released, what
# doesn't, what main looks like afterwards, and what the owner is told. Needs
# cargo, jq and crates.io. The advisories are made up (a stand-in cargo-deny), and
# so is GitHub.
#
#   test_release_scripts.sh
set -euo pipefail

scripts=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The scripts make temporary folders too, and a runner would throw them away.
mkdir "$work/tmp"
export TMPDIR="$work/tmp"
# cargo would start a shared sccache server in that folder, and it outlives it.
export RUSTC_WRAPPER=""
export CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"
export HOME="$work" GIT_CONFIG_NOSYSTEM=1
git() { command git -c user.name=T -c user.email=t@example.com "$@"; }
failures=0
check() { # DESCRIPTION COMMAND...
  local what=$1
  shift
  if "$@" > /dev/null 2>&1; then echo "ok:   $what"; else echo "FAIL: $what"; failures=$((failures + 1)); fi
}
refute() { # DESCRIPTION COMMAND...
  local what=$1
  shift
  if "$@" > /dev/null 2>&1; then echo "FAIL: $what"; failures=$((failures + 1)); else echo "ok:   $what"; fi
}

# Stands in for GitHub. Everything tagged is published, unless ON_GITHUB says
# what is. Who merged the pull request of commit MERGED_COMMIT is in MERGED_*.
# What has API_DOWN in it fails. ISSUE is open, opened by ISSUE_BY. NO_PR says that only a fork has a pull
# request. What would be written goes to WROTE.
mkdir "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
filter() { jq -r "${args[-1]}"; }
args=("$@")
if [ -n "${API_DOWN:-}" ]; then case "$*" in *"$API_DOWN"*) echo "HTTP 502" >&2; exit 1 ;; esac; fi
case "$1 $2" in
  "release list") if [ "${ON_GITHUB-all}" = all ]; then git tag; else echo "$ON_GITHUB"; fi | jq -R '{tagName: .}' | jq -s . | filter ;;
  "release view") echo "The notes." ;;
  "issue list") jq -n --arg title "${ISSUE:-}" --arg by "${ISSUE_BY:-app/github-actions}" '[{number: 5, title: $title, author: {login: $by}}]' | filter ;;
  "pr list") echo '[{"number": 8, "url": "theirs", "isCrossRepository": true}, {"number": 9, "url": "ours", "isCrossRepository": false}]' |
    jq --arg none "${NO_PR:-}" 'map(select($none == "" or .isCrossRepository))' | filter ;;
  "pr create" | "pr edit" | "pr close") echo "$*" >> "$WROTE" ;;
  "pr merge") echo "$*" >> "$WROTE"; [ "${STAYS_OPEN:-}" ] || git push --quiet origin release-back:main ;;
  "pr view") jq -n --arg state "$([ "${STAYS_OPEN:-}" ] && echo OPEN || echo MERGED)" '{state: $state}' | filter ;;
  api\ */git/matching-refs/*) git for-each-ref --format='{"ref": "%(refname)"}' "refs/tags/${2##*/}*" | jq -s . | filter ;;
  api\ */commits/"${MERGED_COMMIT:-none}"/pulls) jq -n --arg ref "${MERGED_BRANCH:-release-next}" --arg from "${MERGED_FROM:-owner/scratch}" --argjson at "${MERGED_AT:-1}" \
    '[{number: 7, merged_at: $at, head: {ref: $ref, repo: {full_name: $from}}, base: {repo: {full_name: "owner/scratch"}}}]' | filter ;;
  api\ */commits/*/pulls) echo '[]' | filter ;;
  api\ */pulls/7) jq -n --arg by "${MERGED_BY:-owner}" --arg sha "${MERGED_HEAD:-$(git rev-parse release-next)}" '{merged_by: {login: $by}, head: {sha: $sha}}' | filter ;;
  api\ */commits/*) jq -n --arg sha "$(git rev-parse "${2##*/}^")" '{parents: [{sha: $sha}]}' | filter ;;
  "issue "* | "workflow run") echo "$*" >> "$WROTE" ;;
  *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
STUB
# Stands in for the AUR: both packages have the newest tag, unless ON_AUR says
# what scratch-bin has.
cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
newest=$(git tag --list 'v*' --sort=-v:refname | head -n1)
jq -n --arg all "${newest#v}-1" --arg bin "${ON_AUR-${newest#v}-1}" --arg type "${AUR_SAYS:-multiinfo}" \
  '{type: $type, results: [{Name: "scratch", Version: $all}, ({Name: "scratch-bin", Version: $bin} | select($bin != ""))]}'
STUB
chmod +x "$work/bin/curl"
export WROTE="$work/wrote"
chmod +x "$work/bin/gh"
export GITHUB_REPOSITORY=owner/scratch

# Flags every BAD_CRATE (itoa) up to patch version BAD_PATCH in the lockfile next
# to the manifest, and as another advisory those from BAD_FROM on. OPEN_CRATE has
# a third one in every version that starts with OPEN_IN. BAD_LICENSE is the
# exit code for the licenses, of a manifest that has BAD_LICENSE_IN in its name.
# What was asked goes to AUDITS.
cat > "$work/bin/cargo-deny" <<'STUB'
#!/usr/bin/env bash
args=$*
while [ $# -gt 0 ]; do [ "$1" = --manifest-path ] && manifest=$2; shift; done
echo "$args" >> "${AUDITS:-/dev/null}"
case " $args " in *" bans "*) case "$manifest" in *"${BAD_LICENSE_IN:-}"*) exit "${BAD_LICENSE:-0}" ;; *) exit 0 ;; esac ;; esac
[ "${BREAK_AUDIT:-}" ] && { echo '{"type":"log"}' >&2; exit 1; }
version_of() { awk -F'"' -v crate="$1" '/^name = /{n=$2} /^version = /&&n==crate{print $2}' "$(dirname "$manifest")/Cargo.lock"; }
status=0
flag() { # CRATE VERSION ID
  status=1
  echo "{\"type\":\"diagnostic\",\"fields\":{\"code\":\"vulnerability\",\"graphs\":[{\"Krate\":{\"name\":\"$1\",\"version\":\"$2\"}}],\"advisory\":{\"id\":\"$3\",\"title\":\"Bad \`digits\`\"}}}" >&2
}
crate=${BAD_CRATE:-itoa}
found=$(version_of "$crate")
if [ -n "$found" ] && [ "${found##*.}" -le "${BAD_PATCH:-0}" ]; then flag "$crate" "$found" RUSTSEC-0000-0001; fi
if [ -n "$found" ] && [ "${found##*.}" -ge "${BAD_FROM:-999}" ]; then flag "$crate" "$found" RUSTSEC-0000-0002; fi
if [ -n "${OPEN_CRATE:-}" ]; then
  found=$(version_of "$OPEN_CRATE")
  case "$found" in "${OPEN_IN:-}"?*) flag "$OPEN_CRATE" "$found" RUSTSEC-0000-0003 ;; esac
fi
echo '{"type":"summary","fields":{}}' >&2
exit $status
STUB
chmod +x "$work/bin/cargo-deny"

# The real git and cargo, but one git command that BREAK_GIT is part of fails,
# and without REGISTRY cargo can't look for updates.
cat > "$work/bin/git" <<STUB
#!/usr/bin/env bash
if [ -n "\${BREAK_GIT:-}" ]; then case " \$* " in *" \$BREAK_GIT"*) echo "fatal: broken" >&2; exit 128 ;; esac; fi
exec "$(type -P git)" "\$@"
STUB
cat > "$work/bin/cargo" <<STUB
#!/usr/bin/env bash
if [ "\${REGISTRY:-up}" = down ] && [ "\$1" = update ]; then case " \$* " in *" -p "*) echo "error: download failed" >&2; exit 101 ;; esac; fi
exec "$(type -P cargo)" "\$@"
STUB
chmod +x "$work/bin/git" "$work/bin/cargo"
export PATH="$work/bin:$PATH"

# A 1.0.0 released today using itoa 1.0.5, then a main with an unreleased feature
# and itoa 1.0.10.
project() {
  rm -rf "$work/project"
  mkdir -p "$work/project/src" "$work/project/.github"/{scripts,workflows}
  cd "$work/project"
  git init --quiet --initial-branch main
  # Like a runner: nobody has told git who they are.
  git config user.useConfigOnly true
  printf '[package]\nname = "scratch"\nversion = "1.0.0"\nedition = "2021"\n\n[dependencies]\nitoa = "1"\n' > Cargo.toml
  echo 'fn main() {}' > src/main.rs
  printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > CHANGELOG.md
  echo 'Install v1.0.0, not 11.0.0.' > README.md
  echo /target > .gitignore
  touch deny.toml
  echo old | tee .github/workflows/ci.yml > .github/workflows/gone.yml
  cp "$scripts"/{release_lib,security_release,release_pr,release_issues,bring_back}.sh .github/scripts/
  # shellcheck disable=SC2016 # for the script to expand
  printf '#!/bin/sh\necho "checks $*" >> "$WROTE"\nexit "${CHECKS_FAIL:-0}"\n' > .github/scripts/check_branch.sh
  chmod +x .github/scripts/check_branch.sh
  cat > .github/scripts/release_config.sh <<'CONFIG'
APP=Scratch SHIPPED_CRATE=Cargo.toml BUILD_WORKFLOW=release.yml KEEP_UNRELEASED=no
AUR_PACKAGES=(scratch scratch-bin)
VERSIONED_DOCS=(README.md docs/newer.md)
UNSHIPPED=(.github '*.md')
release_subject() { echo "chore(release): v$1"; }
automatic_section() { printf '## [%s] - now\n\n- Automatic.\n' "$1"; }
prepared_section() { printf '## [%s] - now\n\n' "$1"; cat "$2" "$3" | grep . || echo "- Nothing to name."; }
link_changelog() { :; }
also_major() { [ ! -f broken ] || return 2; ! git diff --quiet "$1" HEAD -- protocol; }
ask_first() {
  test ! -f broken-rule
  git diff --name-only "$1" HEAD -- hardware | sed 's/$/ writes to the hardware/'
}
CONFIG
  cargo generate-lockfile --quiet
  cargo update --quiet -p itoa --precise 1.0.5
  git add -A
  git commit --quiet -m "feat: first"
  GIT_COMMITTER_DATE=${RELEASED:-$(date -u +%FT%TZ)} git tag -a v1.0.0 -m "Scratch 1.0.0"
  echo '// unreleased' > src/feature.rs
  echo new > .github/workflows/ci.yml
  rm .github/workflows/gone.yml
  git add -A
  git commit --quiet -m "feat: unreleased work"
  cargo update --quiet -p itoa --precise 1.0.10
  git commit --quiet -am "fix(deps): update itoa"
}
run() { # SCRIPT ARGS...: writes what the script printed to $work/out
  local script=.github/scripts/$1
  shift
  rm -rf "$work/plan"
  mkdir "$work/plan"
  OUT="$work/plan" "$script" "$@" > "$work/out" 2> "$work/err"
}
value() { sed -n "s/^$1=//p" "$work/out"; }
says() { [ "$(value "$1")" = "$2" ]; }
wrote() { grep -q -- "$1" "$WROTE"; }
because() { grep -q -- "^reason=.*$1" "$work/out"; }
itoa_in() { [ "$(git show "$1:${3:-Cargo.lock}" | awk -F'"' '/^name = /{n=$2} /^version = /&&n=="itoa"{print $2}')" = "$2" ]; }

project
run security_release.sh plan
check "a release of today stays" says action none

BAD_PATCH=12 run security_release.sh plan
check "nothing is released while main has no fix" says action none

export BAD_PATCH=7
run security_release.sh plan
sha=$(value sha)
check "a fix on main is released" says action release
check "as the next patch version" says tag v1.0.1
check "with main's version of the crate" itoa_in "$sha" 1.0.10
refute "without the unreleased feature" git cat-file -e "$sha:src/feature.rs"
check "changing only what a release changes" test "$(git diff --name-only v1.0.0 "$sha" | paste -sd' ')" = ".github/workflows/ci.yml .github/workflows/gone.yml CHANGELOG.md Cargo.lock Cargo.toml README.md"
check "with main's workflow files, which GitHub insists on" git diff --quiet main "$sha" -- .github/workflows
check "docs name the new version, and only it" test "$(git show "$sha:README.md")" = "Install v1.0.1, not 11.0.0."
check "the tag says it is automatic" grep -q '^Released automatically .* Not signed' "$work/plan/tag.txt"
check "the notes carry no markup from the advisory" grep -q 'Bad digits' "$work/plan/notes.md"

git tag -a v1.0.1 -F "$work/plan/tag.txt" "$sha"
run security_release.sh merge-back v1.0.1
check "main takes the new version" grep -q '^version = "1.0.1"' Cargo.toml
check "main keeps the feature" test -f src/feature.rs
check "main's history has the tag" git merge-base --is-ancestor v1.0.1 HEAD
check "main's changelog lists it once" test "$(grep -c '^## \[1.0.1\]' CHANGELOG.md)" = 1
run security_release.sh plan
check "the same fix isn't released twice" says action none

run release_pr.sh
check "the feature is prepared for the next release" says ready true
check "as a minor version" says version 1.1.0
git switch --quiet main

run security_release.sh undo v1.0.0
sha=$(value sha)
check "undoing makes a newer version" says tag v1.0.2
check "with the older crate" itoa_in "$sha" 1.0.5
check "and main's workflow files" git diff --quiet main "$sha" -- .github/workflows
check "and keeps the withdrawn release in the changelog" grep -q '^## \[1.0.1\]' <(git show "$sha:CHANGELOG.md")
git tag -a v1.0.2 -F "$work/plan/tag.txt" "$sha"
run security_release.sh merge-back v1.0.2
run security_release.sh plan
check "after an undo, automatic releases pause" says action hold

run release_pr.sh
check "the release pull request says so" grep -q '^\*\*v1.0.2 undid a release.*paused, security fixes included.*releases 1.1.0 and starts' "$work/plan/body.md"
refute "and promises nothing else" grep -qE "releases itself|don't wait" "$work/plan/body.md"
git switch --quiet main
git merge --quiet --squash release-next
git commit --quiet -m "chore(release): v1.1.0 (#7)"
run security_release.sh plan
check "until the release pull request is merged" says tag v1.1.0

project
for n in 1 2 3; do
  git tag -a "v0.0.$n" -m "Scratch" -m "Released automatically by GitHub Actions."
done
run security_release.sh plan
check "a fourth automatic release in a week is held" says action hold

project
sed -i 's/^itoa = "1"/itoa = "0.4"/' Cargo.toml
cargo update --quiet
git commit --quiet -am "fix(deps)!: another itoa"
run security_release.sh plan
check "a fix that only a major version has is held" says action hold
check "and the reason says what to do" grep -q 'Merge the release pull request' "$work/out"

project
sed -i 's/^itoa = "1"/itoa = "0.4"/' Cargo.toml
cargo update --quiet
git commit --quiet -am "fix(deps): another itoa"
run security_release.sh plan
check "a fix that needs more than the lockfile releases main that day" says tag v1.1.0

project
refute "an audit that breaks is an error, not a pass" env BREAK_AUDIT=1 OUT="$work/plan" .github/scripts/security_release.sh plan

# Ordinary releases. Nothing is vulnerable from here on, unless a test says so.
unset BAD_PATCH
RELEASED="$(date -u -d '8 days ago' +%FT%TZ)"
export RELEASED

project
run security_release.sh plan
sha=$(value sha)
check "main is released once the last release is a week old" says tag v1.1.0
check "as an ordinary release" says kind ordinary
check "with everything on main" git cat-file -e "$sha:src/feature.rs"
check "as one commit on top of main" test "$(git rev-parse "$sha^")" = "$(git rev-parse main)"
check "that changes only the version and the changelog" test "$(git diff --name-only main "$sha" | paste -sd' ')" = "CHANGELOG.md Cargo.lock Cargo.toml README.md"
check "its tag counts as automatic" grep -q '^Released automatically' "$work/plan/tag.txt"
check "its notes say how to verify it" grep -q 'gh attestation verify' "$work/plan/notes.md"
check "main itself is untouched" test -z "$(git status --porcelain)"

# While it is built and tested, more lands on main.
printf '# Changelog\n\n## Unreleased\n\n### Fixed\n\n- Later.\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > CHANGELOG.md
echo '// later' > src/later.rs
git add -A
git commit --quiet -m "fix: later"
later=$(git rev-parse HEAD)
git tag -a v1.1.0 -F "$work/plan/tag.txt" "$sha"
run security_release.sh merge-back v1.1.0
check "main takes an ordinary release back" grep -q '^version = "1.1.0"' Cargo.toml
check "and keeps what landed meanwhile" test -f src/later.rs
check "still listed as unreleased" test "$(sed -n '/^## Unreleased/,/^## \[1.1.0\]/p' CHANGELOG.md | paste -sd'|')" = "## Unreleased||### Fixed||- Later.||## [1.1.0] - now"
before=$(git rev-parse HEAD)
run security_release.sh merge-back v1.1.0
check "bringing it back twice changes nothing" test "$(git rev-parse HEAD)" = "$before"
run security_release.sh plan
check "what landed meanwhile waits for the next week" says action none
check "a re-run of the same release may publish" .github/scripts/security_release.sh may-publish v1.1.0 "$sha"
refute "the same version from another commit may not" .github/scripts/security_release.sh may-publish v1.1.0 "$later"
refute "an older release started again may not" .github/scripts/security_release.sh may-publish v1.0.1 "$later"
check "the next release may" .github/scripts/security_release.sh may-publish v1.1.1 "$later"

# What a release says is taken out of Unreleased, whatever else is there.
project
printf '# Changelog\n\n## Unreleased\n\n### Added\n\n- A feature.\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > CHANGELOG.md
git commit --quiet -am "docs: say what is new"
run security_release.sh plan
git tag -a v1.1.0 -F "$work/plan/tag.txt" "$(value sha)"
check "the release has what Unreleased says" grep -q '^- A feature' "$work/plan/notes.md"
sed -i 's/^- A feature\.$/&\n- Another.\n\n### Fixed\n\n- A bug./' CHANGELOG.md
git commit --quiet -am "fix: a bug"
run security_release.sh merge-back v1.1.0
check "and only that leaves it" test "$(sed -n '/^## Unreleased/,/^## \[1.1.0\]/p' CHANGELOG.md | paste -sd'|')" = "## Unreleased||### Added||- Another.||### Fixed||- A bug.||## [1.1.0] - now"
check "the released line is listed once" test "$(grep -c '^- A feature' CHANGELOG.md)" = 1

RELEASED="$(date -u -d '7 days ago' +%FT23:59:59Z)" project
run security_release.sh plan
check "a week is counted in days, so the daily run doesn't miss it by an hour" says tag v1.1.0
RELEASED="$(date -u -d '6 days ago' +%FT00:00:00Z)" project
run security_release.sh plan
check "a younger release keeps main waiting" says action none
NOW=true run security_release.sh plan
check "unless it is asked for now" says tag v1.1.0

# A security fix and an ordinary release are due at once.
project
BAD_PATCH=7 run security_release.sh plan
check "the security fix goes first" says kind security
check "alone" says tag v1.0.1
git tag -a v1.0.1 -F "$work/plan/tag.txt" "$(value sha)"
run security_release.sh merge-back v1.0.1
run security_release.sh plan
check "and the rest waits a week from then" says action none
NOW=true run security_release.sh plan
check "to go out on top of it" says tag v1.1.0

project
BAD_PATCH=12 run security_release.sh plan
check "a vulnerability without a fix doesn't stop an ordinary release" says tag v1.1.0
BAD_LICENSE=1 run security_release.sh plan
check "a license cargo-deny refuses does" says action hold
git checkout --quiet -b theirs
echo more >> src/main.rs
git -c user.name=someone -c user.email=ping@cptdawn.dev commit --quiet -am "by hand"
git update-ref refs/remotes/origin/release-next theirs
git switch --quiet main
run security_release.sh plan
check "a release pull request changed by hand isn't passed over" says action hold
check "and the reason says by whom" because "someone has changed the release pull request"
NO_PR=1 run security_release.sh plan
check "a branch that outlived its pull request holds nothing" says action release
fails() { # DESCRIPTION VAR=VALUE...: planning is an error, not "no"
  refute "$1" env "${@:2}" OUT="$work/plan" .github/scripts/security_release.sh plan
}
fails "a pull request that can't be looked up is an error" API_DOWN="pr list"
fails "so are tags that can't be listed" BREAK_GIT="tag --list"
fails "and a comparison that can't be made" BREAK_GIT="diff --name-only v1.0.0"
fails "and a tag that can't be read" BREAK_GIT="for-each-ref --format=%(contents)"
fails "and releases that can't be counted" BREAK_GIT="for-each-ref --format=%(creatordate:unix) %(contents)"

project
git reset --quiet --hard v1.0.0
cargo update --quiet -p itoa --precise 1.0.10
sed -i 's/^\[dependencies\]$/[dev-dependencies]/' Cargo.toml
git commit --quiet -am "test: itoa is for tests"
sed -i '0,/^version = "1.0.0"/s//version = "1.0.1"/' Cargo.toml
sed -i 's/^## \[1.0.0\]/## [1.0.1] - now\n\n- Tests.\n\n&/' CHANGELOG.md
cargo update --quiet --workspace
git commit --quiet -am "chore(release): v1.0.1"
GIT_COMMITTER_DATE=$RELEASED git tag -a v1.0.1 -m "Scratch 1.0.1"
cargo update --quiet -p itoa --precise 1.0.11
git commit --quiet -am "fix(deps): update itoa"
run security_release.sh plan
check "an update of a dev-dependency releases nothing" says reason "nothing that ships has changed since v1.0.1"
sed -i 's/^itoa = "1"/itoa = "1.0.9"/' Cargo.toml
printf '\n# For the tests.\n[target."cfg(unix)".dev-dependencies]\ncfg-if = "1"\n\n[dev-dependencies.ryu]\nversion = "1"\n' >> Cargo.toml
cargo update --quiet --workspace
git commit --quiet -am "test: more crates for the tests"
run security_release.sh plan
check "nor does another dev-dependency in Cargo.toml" says reason "nothing that ships has changed since v1.0.1"
run release_pr.sh
check "which gets no release pull request" says ready false
printf '\n[workspace.dependencies]\nfnv = { version = "1", default-features = false }\n' >> Cargo.toml
sed -i 's/^\[dev-dependencies\]$/&\nfnv.workspace = true/' Cargo.toml
cargo update --quiet --workspace
git commit --quiet -am "test: fnv from the workspace"
run security_release.sh plan
check "nor one that the workspace names" says reason "nothing that ships has changed since v1.0.1"
tests_only=$(git rev-parse HEAD)
ships() { # DESCRIPTION
  git commit --quiet -am "fix: $1"
  run security_release.sh plan
  check "$1 in Cargo.toml is released" says tag v1.0.2
  git reset --quiet --hard "$tests_only"
}
printf '\n[profile.release]\nopt-level = 3\n' >> Cargo.toml
ships "a build setting"
sed -i 's/^\[dev-dependencies\]$/[dependencies]\nfnv.workspace = true\n\n&/' Cargo.toml
git commit --quiet -am "fix: ship fnv"
sed -i '0,/^version = "1.0.1"/s//version = "1.0.2"/' Cargo.toml
sed -i 's/^## \[1.0.1\]/## [1.0.2] - now\n\n- Fnv.\n\n&/' CHANGELOG.md
cargo update --quiet --workspace
git commit --quiet -am "chore(release): v1.0.2"
GIT_COMMITTER_DATE=$RELEASED git tag -a v1.0.2 -m "Scratch 1.0.2"
sed -i 's/, default-features = false//' Cargo.toml
git commit --quiet -am "fix: fnv with its features"
run security_release.sh plan
check "a shipped crate's feature that the workspace names is released" says tag v1.0.3

# Major versions.
for message in "feat!: new config" "fix(api)!: new config" "feat: new config

BREAKING CHANGE: the old one is gone" "feat: new config (#3)

* feat(config)!: drop the old one" "feat!:new config" "feat (api)!: new config" "fix: next line

BREAKING CHANGE:
the old one is gone" "fix: a bullet

* BREAKING CHANGE: the old one is gone" "fix: several

BREAKING CHANGES: the old ones are gone" "feat: a

BREAKING: the old one is gone" "feat: b

BREAKING CHANGE the old one is gone" "feat: c

BREAKING old configs no longer load" "✨ feat!: new config" "chore-x!: new config" ":sparkles: feat!: new config"; do
  project
  git commit --quiet --allow-empty -m "$message"
  run security_release.sh plan
  check "a major version doesn't release itself (${message%%$'\n'*})" says action none
done
NOW=true run security_release.sh plan
check "not even when asked for now" says action none
BAD_PATCH=7 run security_release.sh plan
check "and a security fix doesn't wait for it" says tag v1.0.1

project
git commit --quiet --allow-empty -m "fix: no breaking change, they said"
run security_release.sh plan
check "a commit that only mentions one doesn't" says tag v1.1.0
touch broken
refute "a project rule that fails is an error, not a no" env OUT="$work/plan" .github/scripts/security_release.sh plan
rm broken

project
echo 2 > protocol
git add protocol
git commit --quiet -m "feat: new protocol"
run security_release.sh plan
check "the project's own rule makes one too" grep -q '^reason=2.0.0 is a major version' "$work/out"
run release_pr.sh
check "the release pull request asks for it" says major true
check "and says that merging is the yes" grep -q 'Merging this is your yes' "$work/plan/body.md"
git update-ref refs/remotes/origin/release-next release-next
git switch --quiet main
run release_pr.sh
check "it is asked again while nothing changes" says major true
check "without a new commit" says ready current
git merge --quiet --squash release-next
git commit --quiet -m "chore(release): v2.0.0 (#7)"
merged=$(git rev-parse HEAD)
run security_release.sh plan
check "a major version someone else put on main is held" says action hold
MERGED_COMMIT=$merged MERGED_BY=someone run security_release.sh plan
check "also when somebody else merged it" says action hold
MERGED_COMMIT=$merged MERGED_FROM=fork/scratch run security_release.sh plan
check "or when it came from a fork's release-next" says action hold
MERGED_COMMIT=$merged MERGED_BRANCH=feature run security_release.sh plan
check "or from any other branch" says action hold
MERGED_COMMIT=$merged MERGED_AT=null run security_release.sh plan
check "or wasn't merged" says action hold
MERGED_COMMIT=$merged run security_release.sh plan
check "the owner's merge releases it" says tag v2.0.0
check "main's own commit" says sha "$merged"
check "with its changelog as the notes" grep -q 'indirect ones only\|itoa' "$work/plan/notes.md"
echo '// fix' >> src/main.rs
git commit --quiet -am "fix: what the release's checks found"
MERGED_COMMIT=$merged run security_release.sh plan
check "after a failed release, so does a fix on main" says sha "$(git rev-parse HEAD)"
git tag -a v2.0.0 -F "$work/plan/tag.txt" HEAD
before=$(git rev-parse HEAD)
run security_release.sh merge-back v2.0.0
check "there is nothing to bring back then" test "$(git rev-parse HEAD)" = "$before"

project
git commit --quiet --allow-empty -m "feat!: new config"
run release_pr.sh
git switch --quiet main
git merge --quiet --no-ff release-next -m "Merge pull request #7"
MERGED_COMMIT=$(git rev-parse HEAD) run security_release.sh plan
check "a merge commit is a yes as much as a squash" says tag v2.0.0

project
run release_pr.sh
git switch --quiet main
git merge --quiet --no-ff release-next -m "Merge pull request #7"
git commit --quiet --allow-empty -m "feat!: one more thing"
run security_release.sh plan
check "a breaking change doesn't slip into a minor version" says action hold

# A change that the repository wants the owner's yes for (ask_first).
hardware() { # MESSAGE
  echo "$1" >> hardware
  git add hardware
  git commit --quiet -m "$1"
}
merge_release_pr() {
  git switch --quiet main
  git merge --quiet --squash release-next > /dev/null
  git commit --quiet -m "chore(release): the next one (#7)"
  merged=$(git rev-parse HEAD)
}
reason="hardware writes to the hardware"
project
hardware "fix: a register"
run security_release.sh plan
check "a change that asks first doesn't release itself" says reason "1.1.0 needs the owner's yes ($reason) and waits for the owner to merge the release pull request"
check "which is no failure" says action none
NOW=true run security_release.sh plan
check "not even when asked for now" says action none
BAD_PATCH=7 run security_release.sh plan
check "a security fix doesn't wait for it" says tag v1.0.1
refute "nor does it bring the change along" git cat-file -e "$(value sha):hardware"
run release_pr.sh
check "the release pull request keeps the minor number" says version 1.1.0
check "isn't called a major version" says major false
check "gives the reason" says asks "$reason"
check "and says that merging is the yes" grep -q "^\*\*1.1.0 needs your yes ($reason).*Merging this is your yes" "$work/plan/body.md"
git update-ref refs/remotes/origin/release-next release-next
git switch --quiet main
run release_pr.sh
check "the reason stays while nothing changes" says asks "$reason"
merge_release_pr
run security_release.sh plan
check "such a version that someone else put on main is held" because "1.1.0 waits for the owner's yes ($reason)"
MERGED_COMMIT=$merged MERGED_BY=someone run security_release.sh plan
check "also when somebody else merged it" says action hold
MERGED_COMMIT=$merged run security_release.sh plan
check "the owner's merge releases it" says tag v1.1.0
check "main's own commit, not a major version" says sha "$merged"
echo '// fix' >> src/main.rs
git commit --quiet -am "fix: what the release's checks found"
MERGED_COMMIT=$merged run security_release.sh plan
check "so does a later fix that asks nothing" says sha "$(git rev-parse HEAD)"
MERGED_COMMIT=$merged MERGED_HEAD=$(git commit-tree -p release-next -m "by hand" 'release-next^{tree}') run security_release.sh plan
check "a release pull request changed by hand is no yes" because 'its release pull request was changed by hand'
hardware "fix: another register"
MERGED_COMMIT=$merged run security_release.sh plan
check "nor is it one for what came after it" because 'came after its release pull request was written'

project
run release_pr.sh
git switch --quiet main
hardware "fix: a register the pull request doesn't show"
merge_release_pr
MERGED_COMMIT=$merged run security_release.sh plan
check "or for what came before the merge but isn't in it" because 'came after its release pull request was written'

merge_release_branch() { # Like the button that makes a merge commit.
  git switch --quiet main
  git merge --quiet --no-ff release-next -m "Merge pull request #7"
  merged=$(git rev-parse HEAD)
}
project
hardware "fix: a register"
run release_pr.sh
merge_release_branch
MERGED_COMMIT=$merged run security_release.sh plan
check "a merge commit is a yes too" says sha "$merged"
project
run release_pr.sh
hardware "fix: a register, by hand"
echo '// by hand' >> src/main.rs
git commit --quiet -am "fix: another thing by hand"
merge_release_branch
MERGED_COMMIT=$merged run security_release.sh plan
check "but not for what was added to the branch by hand" because 'its release pull request was changed by hand'
echo 'RELEASE_DOCS=docs/releasing.md' >> .github/scripts/release_config.sh
MERGED_COMMIT=$merged run security_release.sh plan
check "the owner is told where to read on" because 'Release it by hand (docs/releasing.md)'

project
hardware "fix: a register"
git revert --no-edit HEAD > /dev/null
run security_release.sh plan
check "only the difference to the last release counts" says tag v1.1.0

project
hardware "fix: a register"
sed -i 's/^itoa = "1"/itoa = "0.4"/' Cargo.toml
cargo update --quiet
git commit --quiet -am "fix(deps): another itoa"
BAD_PATCH=7 run security_release.sh plan
check "a security fix that only all of main has is held, and named" because "RUSTSEC-0000-0001 in itoa 1.0.5.*The fix is in 1.1.0, which needs the owner's yes ($reason)"

project
hardware "feat!: another register"
run release_pr.sh
check "a major version stays one" says major true
check "and gives the reason too" grep -q "^\*\*2.0.0 is a major version ($reason)" "$work/plan/body.md"
git switch --quiet main
touch broken-rule
run security_release.sh plan
check "a rule that fails holds the release" says action hold
check "and says which" because 'ask_first in release_config.sh failed'
BAD_PATCH=7 run security_release.sh plan
check "but not a security fix" says tag v1.0.1
refute "no release pull request is written then" env OUT="$work/plan" .github/scripts/release_pr.sh

project
run release_pr.sh
merge_release_pr
touch broken-rule
MERGED_COMMIT=$merged run security_release.sh plan
check "a rule that fails holds a merged version too" because 'ask_first in release_config.sh failed'

project
sed -i '/^ask_first() {/,/^}/d' .github/scripts/release_config.sh
hardware "fix: a register"
run security_release.sh plan
check "without the rule nothing asks" says tag v1.1.0
run release_pr.sh
check "nor does the release pull request" grep -qx 'asks=' "$work/out"
sed -i '/^AUR_PACKAGES=/d' .github/scripts/release_config.sh
check "a repository has to say which AUR packages it has" grep -q "doesn't set AUR_PACKAGES" <(OUT="$work/plan" .github/scripts/security_release.sh plan 2>&1)

project
git switch --quiet --detach v1.0.0
git commit --quiet --allow-empty -m "chore(release): v1.0.1"
git tag -a v1.0.1 -m "Scratch" -m "Released automatically by GitHub Actions." -m "Undoes: v1.0.0"
git switch --quiet main
run security_release.sh plan
check "a release that isn't on main yet is brought back first" says action merge-back
check "under its own tag" says tag v1.0.1

project
run security_release.sh plan
git tag -a v1.1.0 -F "$work/plan/tag.txt" "$(value sha)"
run security_release.sh merge-back v1.1.0
run security_release.sh undo v1.0.0
check "an undo replaces an ordinary release too" says tag v1.1.1
git tag -a v1.1.1 -F "$work/plan/tag.txt" "$(value sha)"
run security_release.sh merge-back v1.1.1
NOW=true run security_release.sh plan
check "and pauses ordinary releases" says action hold
run release_pr.sh
git switch --quiet main
git merge --quiet --squash release-next
git commit --quiet -m "chore(release): (#7)"
run security_release.sh plan
check "until the release pull request is merged" says kind ordinary

# A run that died halfway.
RELEASED=""
project
run release_pr.sh
git switch --quiet main
run security_release.sh plan
NOW=true run security_release.sh plan
sha=$(value sha)
git tag -a v1.1.0 -F "$work/plan/tag.txt" "$sha"
ON_GITHUB=v1.0.0 ON_AUR=1.0.0-1 run security_release.sh plan
check "a release that died after its tag goes through again" says action release
check "under the same tag" says tag v1.1.0
check "from the same commit" says sha "$sha"
check "with its notes" grep -q 'itoa 1.0.10' "$work/plan/notes.md"
check "as what it is" says finish true
ON_AUR=1.0.0-1 run security_release.sh plan
check "also when only an AUR package is missing" because 'never reached the AUR package scratch-bin$'
ON_AUR='' run security_release.sh plan
check "or was never published" because 'never reached the AUR package scratch-bin$'
ON_AUR=1:1.2.0-3 run security_release.sh plan
check "a newer AUR package is fine" says action merge-back
refute "an AUR that doesn't answer is an error" env AUR_SAYS=error OUT="$work/plan" .github/scripts/security_release.sh plan
run release_pr.sh
check "meanwhile the release pull request stays as it is" says ready wait
check "and so does the question about a major version" says major unknown
run security_release.sh merge-back v1.1.0
run security_release.sh plan
check "once it is everywhere, nothing is left" says action none
ON_GITHUB=v1.0.0 BAD_PATCH=12 run security_release.sh plan
check "a vulnerability without a fix doesn't keep it from being finished" says finish true

project
ON_AUR=0.9.0-1 run security_release.sh plan
check "a release tagged by hand isn't finished by itself" because 'was tagged by hand'
ON_AUR=0.9.0-1 BAD_PATCH=7 run security_release.sh plan
check "and doesn't keep a security fix back" says tag v1.0.1

project
git tag -a v1.0.1 -m "Scratch 1.0.1"
run security_release.sh plan
check "main may not stay older than the last release" because 'main is at 1.0.0 although v1.0.1 is out'

# One crate has a fix, and another that comes before it in the list has none.
two_crates() { # [CFG_IF]: its version in the last release
  project
  git reset --quiet --hard v1.0.0
  git tag -d v1.0.0 > /dev/null
  echo 'cfg-if = "1"' >> Cargo.toml
  cargo update --quiet --workspace
  if [ -n "${1:-}" ]; then cargo update --quiet -p cfg-if --precise "$1"; fi
  git commit --quiet -am "feat: another crate"
  git tag -a v1.0.0 -m "Scratch 1.0.0"
  cargo update --quiet -p itoa --precise 1.0.10
  git commit --quiet -am "fix(deps): update itoa"
}
two_crates
BAD_PATCH=7 OPEN_CRATE=cfg-if run security_release.sh plan
check "a crate without a fix doesn't hold back one that has it" says kind security
check "the fix is in" itoa_in "$(value sha)" 1.0.10
check "the run says what stays open" because 'still open: RUSTSEC-0000-0003 in cfg-if 1'
check "so do the notes" grep -q 'Still open:.* RUSTSEC-0000-0003 in cfg-if 1' "$work/plan/notes.md"
check "and the tag" grep -q '^Stays open: RUSTSEC-0000-0003' "$work/plan/tag.txt"
refute "which doesn't call it fixed" grep -q '^Fixes:.*0003' "$work/plan/tag.txt"
git tag -a v1.0.1 -F "$work/plan/tag.txt" "$(value sha)"
run security_release.sh merge-back v1.0.1
BAD_PATCH=7 OPEN_CRATE=cfg-if run security_release.sh plan
check "what stays open releases nothing again" says action none

two_crates
sed -i 's/^cfg-if = .*/cfg-if = "0.1"/' Cargo.toml
cargo update --quiet --workspace
git commit --quiet -am "fix(deps): an older cfg-if"
BAD_PATCH=7 OPEN_CRATE=cfg-if OPEN_IN=1. run security_release.sh plan
check "nor does a crate whose fix needs all of main" says kind security
git tag -a v1.0.1 -F "$work/plan/tag.txt" "$(value sha)"
run security_release.sh merge-back v1.0.1
BAD_PATCH=7 OPEN_CRATE=cfg-if OPEN_IN=1. run security_release.sh plan
check "the next run releases main for that one" says kind ordinary
check "without waiting for the week to end" says action release

# main's newer version of the other crate has the same vulnerability.
two_crates 1.0.0
cargo update --quiet -p cfg-if --precise 1.0.1
git commit --quiet -am "chore(deps): update cfg-if"
BAD_PATCH=7 OPEN_CRATE=cfg-if run security_release.sh plan
check "an update that fixes nothing doesn't hold back one that does" says tag v1.0.1
check "and isn't in the release" grep -qx 'cfg-if@1.0.0' <(git show "$(value sha):Cargo.lock" | awk -F'"' '/^name = /{n=$2} /^version = /{print n "@" $2}')
check "which names the version it has" grep -q 'Still open:.* RUSTSEC-0000-0003 in cfg-if 1.0.0\.' "$work/plan/notes.md"
refute "and no other update" grep -q 'came along' "$work/plan/notes.md"

# What main ships has the fix, though its lockfile has no newer version.
project
cargo update --quiet -p itoa --precise 1.0.4
git commit --quiet -am "fix(deps): an older itoa"
BAD_FROM=5 run security_release.sh plan
check "a fix that is an older version goes out the same day" says tag v1.1.0
check "with all of main" says kind ordinary

# One fix needs all of main, and the other crate has none.
two_crates
sed -i 's/^itoa = "1"/itoa = "0.4"/' Cargo.toml
cargo update --quiet --workspace
git commit --quiet -am "fix(deps): another itoa"
BAD_PATCH=7 OPEN_CRATE=cfg-if run security_release.sh plan
check "a crate without a fix doesn't hold back one that needs all of main" says kind ordinary
check "which goes out the same day" says action release
check "with what stays open in its notes" grep -q 'Still open:.* RUSTSEC-0000-0003 in cfg-if 1' "$work/plan/notes.md"
run security_release.sh plan
check "without any fix it waits for its week" says action none
BAD_PATCH=7 fails "main isn't released because crates.io is down" REGISTRY=down

# main has a version that can't be released. A security fix doesn't wait for it.
project
sed -i '0,/^version = "1.0.0"/s//version = "1.1.0-rc.1"/' Cargo.toml
cargo update --quiet --workspace
git commit --quiet -am "chore: try 1.1.0"
run security_release.sh plan
check "a pre-release on main isn't released" because "isn't a plain version"
BAD_PATCH=7 run security_release.sh plan
check "a security fix goes out all the same" says tag v1.0.1
BAD_PATCH=12 run security_release.sh plan
check "a hold names the vulnerability" because 'known vulnerability (RUSTSEC-0000-0001 in itoa 1.0.5)'

project
run release_pr.sh
git switch --quiet main
git merge --quiet --squash release-next > /dev/null
git commit --quiet -m "chore(release): v1.1.0 (#7)"
BAD_FROM=10 run security_release.sh plan
check "a merged version with a new vulnerability is held" because "main has a vulnerability that v1.0.0 doesn't: itoa RUSTSEC-0000-0002"
BAD_LICENSE=1 run security_release.sh plan
check "so is one with a license cargo-deny refuses" because 'cargo-deny refuses'
BAD_PATCH=7 run security_release.sh plan
check "the security fix goes before a merged version" says tag v1.0.1
git tag -a v1.0.1 -F "$work/plan/tag.txt" "$(value sha)"
run security_release.sh merge-back v1.0.1
check "which keeps its number" grep -q '^version = "1.1.0"' Cargo.toml
check "and its place in the changelog" test "$(grep '^## ' CHANGELOG.md | paste -sd' ')" = "## [1.1.0] - now ## [1.0.1] - now ## [1.0.0] - 2026-01-01"
run security_release.sh plan
check "and is next" says tag v1.1.0

# The same, when both would be 1.0.1.
project
git reset --quiet --hard v1.0.0
cargo update --quiet -p itoa --precise 1.0.10
git commit --quiet -am "fix(deps): update itoa"
run release_pr.sh
git switch --quiet main
git merge --quiet --squash release-next > /dev/null
git commit --quiet -m "chore(release): v1.0.1 (#7)"
BAD_PATCH=7 run security_release.sh plan
git tag -a v1.0.1 -F "$work/plan/tag.txt" "$(value sha)"
run security_release.sh merge-back v1.0.1
check "a security release takes the number of a merged one" test "$(sed -n '/^## \[1.0.1\]/,/^## \[1.0.0\]/p' CHANGELOG.md | paste -sd'|')" = "## [1.0.1] - now||- Automatic.||## [1.0.0] - 2026-01-01"
check "whose changes are unreleased again" grep -q '^## Unreleased' CHANGELOG.md

# An undo, with a version on main that was merged before it.
project
NOW=true run security_release.sh plan
git tag -a v1.1.0 -F "$work/plan/tag.txt" "$(value sha)"
run security_release.sh merge-back v1.1.0
echo '// more' >> src/feature.rs
git commit --quiet -am "feat: more"
run release_pr.sh
git switch --quiet main
git merge --quiet --squash release-next > /dev/null
git commit --quiet -m "chore(release): v1.2.0 (#7)"
merged=$(git rev-parse HEAD)
run security_release.sh undo v1.0.0
git tag -a v1.1.1 -F "$work/plan/tag.txt" "$(value sha)"
git merge --quiet --strategy ours -m "bring it back by hand" v1.1.1
run security_release.sh plan
check "an undo also pauses a version merged before it" because 'undid a release after main got the version 1.2.0'
git reset --quiet --hard "$merged"
run security_release.sh merge-back v1.1.1
check "main gives that version up" grep -q '^version = "1.1.1"' Cargo.toml
run security_release.sh plan
check "and stays paused" because 'undid a release, so automatic releases are paused'
run release_pr.sh
check "the release pull request offers it again" says version 1.2.0
git switch --quiet main
git merge --quiet --squash release-next > /dev/null
git commit --quiet -m "chore(release): v1.2.0 (#10)"
run security_release.sh plan
check "and merging that one releases it" says tag v1.2.0

# A release that never came back to main comes with the next one.
project
sed -i 's/^## \[1.0.0\]/## Unreleased\n\n- Later.\n\n&/' CHANGELOG.md
git commit --quiet -am "docs: what is new"
NOW=true run security_release.sh plan
git tag -a v1.1.0 -F "$work/plan/tag.txt" "$(value sha)"
git switch --quiet --detach v1.1.0
echo >> README.md
git commit --quiet -am "chore: next"
sed -i 's/^## \[1.1.0\]/## [1.1.1] - now\n\n- Next.\n\n&/' CHANGELOG.md
git commit --quiet -am "chore(release): v1.1.1"
git tag -a v1.1.1 -m "Released automatically"
git switch --quiet main
run security_release.sh merge-back v1.1.1
check "main's changelog gets every release it lacks, in order" test "$(grep '^## ' CHANGELOG.md | paste -sd' ')" = "## [1.1.1] - now ## [1.1.0] - now ## [1.0.0] - 2026-01-01"
check "and lists what each had once" test "$(grep -c '^- Later' CHANGELOG.md)" = 1

# What is in an ordinary release, and what keeps it back.
RELEASED="$(date -u -d '8 days ago' +%FT%TZ)"
project
BAD_FROM=10 run security_release.sh plan
check "a vulnerability the last release doesn't have is held" because "main has a vulnerability that v1.0.0 doesn't: itoa RUSTSEC-0000-0002"
BAD_PATCH=7 BAD_FROM=10 run security_release.sh plan
check "also after trying main's version in the last release" because "main has a vulnerability that v1.0.0 doesn't: itoa RUSTSEC-0000-0002"
for n in 1 2 3; do git tag -a "v0.0.$n" -m "Scratch" -m "Released automatically by GitHub Actions."; done
run security_release.sh plan
check "the weekly cap counts for ordinary releases" because 'already 3 or more automatic releases'

project
sed -i 's/^itoa = "1"/itoa = "0.4"/' Cargo.toml
cargo update --quiet
git commit --quiet -am "fix(deps): another itoa"
BAD_PATCH=12 run security_release.sh plan
check "a version with the same vulnerability doesn't stop the weekly release" says kind ordinary
refute "which is no security release" grep -q 'Still open' "$work/plan/notes.md"
RELEASED=""
project
sed -i 's/^itoa = "1"/itoa = "0.4"/' Cargo.toml
cargo update --quiet
git commit --quiet -am "fix(deps): another itoa"
BAD_PATCH=12 run security_release.sh plan
check "but main isn't released early for a fix it doesn't have" because '1.1.0 waits until v1.0.0 is a week old'

# The fix brings a crate along that main doesn't have.
RELEASED=""
project
git reset --quiet --hard v1.0.0
git tag -d v1.0.0 > /dev/null
sed -i 's/^itoa = .*/tokio = { version = "1", features = ["macros"] }/' Cargo.toml
cargo update --quiet
cargo update --quiet -p tokio --precise 1.35.1
git commit --quiet -am "feat: tokio"
git tag -a v1.0.0 -m "Scratch 1.0.0"
sed -i 's/^tokio = .*/tokio = "1"/' Cargo.toml
cargo update --quiet -p tokio --precise 1.38.2
git commit --quiet -am "fix: fewer features"
BAD_CRATE=tokio BAD_PATCH=1 run security_release.sh plan
check "a fix that brings a version main never tested isn't released alone" says kind ordinary
git reset --quiet --hard v1.0.0
cargo update --quiet -p tokio --precise 1.38.2
git commit --quiet -am "fix(deps): update tokio"
BAD_CRATE=tokio BAD_PATCH=1 run security_release.sh plan
check "one that brings versions main has is" says kind security
check "and the notes name them" grep -q '^These came along with them: tokio-macros 2\.[0-9.]*[0-9]\.$' "$work/plan/notes.md"

# Which lockfile changes ship, and which are named.
RELEASED="$(date -u -d '8 days ago' +%FT%TZ)"
project
git reset --quiet --hard v1.0.0
git tag -d v1.0.0 > /dev/null
sed -i "s/^\[dependencies\]$/[target.'cfg(target_arch = \"aarch64\")'.dependencies]/" Cargo.toml
git commit --quiet -am "feat: itoa on aarch64"
GIT_COMMITTER_DATE=$RELEASED git tag -a v1.0.0 -m "Scratch 1.0.0"
cargo update --quiet -p itoa --precise 1.0.10
git commit --quiet -am "fix(deps): update itoa"
run security_release.sh plan
check "an update that only aarch64 gets is released" says tag v1.0.1
check "a crate the project names is in the changelog" test "$(cat "$work/plan/updates")" = "itoa 1.0.10"

project
git reset --quiet --hard v1.0.0
git tag -d v1.0.0 > /dev/null
sed -i 's/^itoa = .*/serde_json = "=1.0.140"/' Cargo.toml
cargo update --quiet
cargo update --quiet -p itoa --precise 1.0.5
git commit --quiet -am "feat: json"
GIT_COMMITTER_DATE=$RELEASED git tag -a v1.0.0 -m "Scratch 1.0.0"
cargo update --quiet -p itoa --precise 1.0.10
git commit --quiet -am "fix(deps): update itoa"
run security_release.sh plan
check "a crate only its dependencies name isn't" test "$(cat "$work/plan/updates")" = "indirect ones only"

project
git reset --quiet --hard v1.0.0
echo '// code' >> src/main.rs
git commit --quiet -am "fix: only code"
run security_release.sh plan
check "a release of code alone is made" says tag v1.0.1
check "and names no updated dependencies" test ! -s "$work/plan/updates"
printf '\n[dev-dependencies]\ncfg-if = "1"\n' >> Cargo.toml
cargo update --quiet --workspace
git commit --quiet -am "test: a crate for the tests"
run security_release.sh plan
check "nor one that is for the tests" test ! -s "$work/plan/updates"

# The checks on a branch that a workflow pushed, by the real check_branch.sh.
# GitHub starts run N for the Nth request. FAILS is the workflow that fails, CUT
# the status that can't be written, MOVED the commit a run is on instead.
mkdir "$work/checks"
cat > "$work/checks/gh" <<'STUB'
#!/usr/bin/env bash
args=("$@")
filter() { jq -r "${args[-1]}"; }
state=$CHECKS_STATE
case "$1 $2" in
  "run watch") echo "$3" >> "$state/watched"; [ "$(sed -n "$3p" "$state/runs")" != "${FAILS:-}" ] ;;
  api\ */dispatches) echo "${2%/dispatches}" | sed 's|.*/||' >> "$state/runs"; jq -n --argjson id "$(wc -l < "$state/runs")" '{workflow_run_id: $id}' | filter ;;
  api\ */jobs) jq -n --arg of "$(basename "$(sed -n "$(basename "${2%/jobs}")p" "$state/runs")" .yml)" \
    '{jobs: [{name: "\($of) tests", conclusion: "success", html_url: "url"}, {name: "\($of) extra", conclusion: "skipped", html_url: "url"}]}' | filter ;;
  api\ */actions/runs/*) jq -n --arg sha "${MOVED:-abc}" '{head_sha: $sha}' | filter ;;
  api\ */status\?*) jq -R '{context: ., state: "success"}' "$state/statuses" | jq -s '{statuses: .}' | filter ;;
  api\ */statuses/abc) for arg in "$@"; do case "$arg" in context=*) [ "${arg#context=}" != "${CUT:-}" ] || exit 1; echo "${arg#context=}" >> "$state/statuses" ;; esac; done ;;
  api\ */commits/*) echo '{"sha": "abc"}' | filter ;;
  *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$work/checks/gh"
export CHECKS_STATE="$work/checks/state"
anew() { rm -rf "$CHECKS_STATE"; mkdir "$CHECKS_STATE"; touch "$CHECKS_STATE"/{runs,watched,statuses}; }
checked() { # VAR=VALUE...
  env PATH="$work/checks:$PATH" PAUSE=0 "$@" "$scripts/check_branch.sh" release-next ci.yml deny.yml
}
has() { [ "$(paste -sd, "$CHECKS_STATE/$1")" = "$2" ]; } # runs|watched|statuses LINES
anew
refute "a workflow that fails is an error" checked FAILS=deny.yml
check "and then no job counts as passed" has statuses ""
check "the checks run again on the same commit" checked FAILS=
check "and it waits for the new runs, not for the earlier ones" has watched 1,2,3,4
check "each job that passed is reported, and then the whole" has statuses "ci tests,deny tests,all checks passed"
check "a commit that passed is fine the next time" checked FAILS=
check "without running anything again" has runs ci.yml,deny.yml,ci.yml,deny.yml
anew
refute "a status that can't be written is an error" checked CUT="deny tests"
check "after that they run again" checked CUT=
check "up to the last status" test "$(tail -n1 "$CHECKS_STATE/statuses")" = "all checks passed"
anew
refute "a branch that moved meanwhile is an error" checked MOVED=def
check "and nothing is reported for it" has statuses ""

# What only the workflows can do.
workflows="$scripts/../workflows"
# shellcheck disable=SC2016 # GitHub's syntax
check "an advisory on main doesn't stop a release on its way back" \
  grep -qF "continue-on-error: \${{ matrix.checks == 'advisories' && github.ref != 'refs/heads/main' }}" "$workflows/deny.yml"
refute "no workflow commits or tags with another address than the owner's public one" grep -rqF 'users.noreply.github.com' "$workflows" "$scripts/release_lib.sh"

# The release pull request.
project
git init --quiet --bare "$work/next.git"
git remote add origin "$work/next.git"
git push --quiet origin main
opens() { # READY [VAR=VALUE...]
  : > "$WROTE"
  env OUT="$work/plan" READY="$1" "${@:2}" .github/scripts/release_pr.sh open
}
run release_pr.sh
check "the release commit has the owner's public address" test "$(git log -1 --format='%an %ae %ce' release-next)" = "github-actions[bot] ping@cptdawn.dev ping@cptdawn.dev"
check "a prepared release is pushed" opens true NO_PR=1
check "and is the branch's commit" test "$(git ls-remote origin refs/heads/release-next | cut -f1)" = "$(git rev-parse release-next)"
check "it gets a pull request" wrote '^pr create .*--head release-next --base main --title chore(release): v1.1.0 .*--assignee owner'
check "whose checks are the ones main requires" wrote '^checks release-next ci.yml deny.yml$'
check "a newer one is pushed too" opens true
check "and updates our own pull request" wrote '^pr edit 9 '
git switch --quiet main
run release_pr.sh
check "a release that is ready stays as it is" says ready current
check "its checks are looked at again" opens current
check "though nothing else happened" test "$(cat "$WROTE")" = "checks release-next ci.yml deny.yml"
refute "and when they fail, that isn't hidden" opens current CHECKS_FAIL=1
NO_PR=1 run release_pr.sh
check "without a pull request it is prepared anew" says ready true
git switch --quiet main
check "nothing happens while another release is on its way" opens wait
check "to any of it" test ! -s "$WROTE"
check "a release that isn't needed any more" opens false
check "closes its pull request" wrote '^pr close 9 '
git switch --quiet release-next
git -c user.name=someone -c user.email=ping@cptdawn.dev commit --quiet --allow-empty -m "by hand"
git push --quiet --force origin release-next
theirs=$(git rev-parse HEAD)
git switch --quiet main
git branch --quiet --force release-next main
run release_pr.sh
check "what someone changed by hand is told apart" says ready changed
check "and nobody is asked about a version it may not show" says major unknown
check "it stays as it is" opens changed
check "with nothing done to it" test ! -s "$WROTE"
check "and nothing pushed" test "$(git ls-remote origin refs/heads/release-next | cut -f1)" = "$theirs"
refute "and no state means a mistake" opens ""
git commit --quiet --allow-empty -m "feat!: new config"
run security_release.sh plan
check "the owner hears that it can't show a major version that came later" because '2.0.0 is a major version, and someone has changed the release pull request by hand'

# The end of a run: back to main through a pull request.
project
git init --quiet --bare "$work/origin.git"
git remote add origin "$work/origin.git"
run security_release.sh plan
sha=$(value sha)
git push --quiet origin main "$sha:refs/heads/security-release"
# shellcheck disable=SC2120 # check and refute pass them
ends() { # VAR=VALUE...
  : > "$WROTE"
  git switch --quiet main
  git fetch --quiet origin
  git reset --quiet --hard origin/main
  env PAUSE=0 "$@" .github/scripts/bring_back.sh "${ENDED:-v1.1.0}" > /dev/null 2>&1
}
on_origin() { [ -n "$(git ls-remote --heads origin "refs/heads/$1")" ]; }
check "a run that failed its checks has nothing to bring back" ends DRY_RUN=false
check "and leaves the commit for a re-run" on_origin security-release
git tag -a v1.1.0 -F "$work/plan/tag.txt" "$sha"
refute "checks that fail stop it" ends CHECKS_FAIL=1
refute "a pull request that doesn't merge is an error" ends STAYS_OPEN=1
check "trying again works" ends
check "main has the release" git merge-base --is-ancestor v1.1.0 origin/main
check "after the checks main requires" wrote '^checks release-back ci.yml deny.yml$'
check "through our own pull request" wrote '^pr merge 9 .*--auto --merge'
check "the release's branch is gone" test -z "$(git ls-remote --heads origin refs/heads/security-release)"
check "and the release pull request is looked at again" wrote '^workflow run release-pr.yml'
refute "but no other release is started" wrote '^workflow run security-release.yml'
check "a re-run without the branch works too" ends
check "a dry run without it as well" ends DRY_RUN=true
sed -i '0,/^version = "1.1.0"/s//version = "1.2.0"/' Cargo.toml
git commit --quiet -am "chore(release): v1.2.0 (#7)"
git push --quiet origin HEAD:main
ends DRY_RUN=false
refute "a run that merged nothing starts no other one" wrote '^workflow run security-release.yml'
security_fix() { # BASE NEW TRAILER
  git switch --quiet --detach "v$1"
  sed -i "0,/^version = .*/s//version = \"$2\"/" Cargo.toml
  cargo update --quiet --workspace
  sed -i "0,/^## \\[/s//## [$2] - now\\n\\n- Fix $2.\\n\\n&/" CHANGELOG.md
  git commit --quiet -am "chore(release): v$2"
  git tag -a "v$2" -m "Released automatically" -m "Fixes: X
$3"
}
security_fix 1.1.0 1.1.1 ""
ENDED=v1.1.1 ends DRY_RUN=false
check "a version merged meanwhile is released next" wrote '^workflow run security-release.yml'
ENDED=v1.1.1 ends DRY_RUN=false
refute "but not again by each run that only retries the AUR" wrote '^workflow run security-release.yml'
git tag -a v1.2.0 -m "Released automatically" origin/main
security_fix 1.2.0 1.2.1 ""
ENDED=v1.2.1 ends DRY_RUN=false
refute "nothing is next when main has nothing merged" wrote '^workflow run security-release.yml'
security_fix 1.2.1 1.2.2 "Stays open: RUSTSEC-0000-0003 in cfg-if 1.0.0"
ENDED=v1.2.2 ends DRY_RUN=false
check "unless a vulnerability is still open" wrote '^workflow run security-release.yml'
git switch --quiet main
git fetch --quiet origin
git reset --quiet --hard origin/main
echo 'REQUIRED_WORKFLOWS=(ci.yml bench.yml deny.yml)' >> .github/scripts/release_config.sh
git commit --quiet -am "ci: main requires another check"
git push --quiet origin HEAD:main
security_fix 1.2.2 1.2.3 ""
ENDED=v1.2.3 ends DRY_RUN=false
check "a project can require other checks" wrote '^checks release-back ci.yml bench.yml deny.yml$'

# The release commit gets to GitHub once. Another push could be refused.
git switch --quiet main
.github/scripts/security_release.sh carry "$(git rev-parse HEAD)" > /dev/null 2>&1
check "the other jobs can fetch a release commit" on_origin security-release
git push --quiet origin --delete security-release
printf '#!/bin/sh\nexit 1\n' > "$work/origin.git/hooks/pre-receive"
chmod +x "$work/origin.git/hooks/pre-receive"
check "one that has its tag isn't pushed again" .github/scripts/security_release.sh carry "$(git rev-parse 'v1.1.0^{commit}')"
refute "a refused push is an error" .github/scripts/security_release.sh carry "$(git rev-parse HEAD)"

# An old run may not replace a newer AUR package.
aur="$work/aur"
git init --quiet "$aur"
check "an AUR package without a commit can be published" .github/scripts/security_release.sh may-replace "$aur" 1.1.0
refute "one that wasn't checked out can't" .github/scripts/security_release.sh may-replace /nowhere 1.1.0
echo 'pkgver=1.1.0' > "$aur/PKGBUILD"
git -C "$aur" add PKGBUILD
git -C "$aur" commit --quiet -m "1.1.0"
check "the same version can" .github/scripts/security_release.sh may-replace "$aur" 1.1.0
check "a newer one can" .github/scripts/security_release.sh may-replace "$aur" 1.10.0
refute "an older one can't" .github/scripts/security_release.sh may-replace "$aur" 1.0.9

# The issues for the owner.
project
tells() { # VAR=VALUE... COMMAND
  : > "$WROTE"
  env "${@:1:$#-1}" RUN_URL=run .github/scripts/release_issues.sh "${*: -1}" 2> "$work/err"
}
stuck="A release needs you"
ready=(PLAN=success ACTION=release KIND=ordinary BASE=v1.0.0 VERSION=1.1.0 TAG=v1.1.0)

tells "${ready[@]}" RELEASE=skipped MERGE_BACK=success report
check "a release that fails its checks asks for the owner" wrote "^issue create --title $stuck .*nothing was published.* --assignee owner"
tells "${ready[@]}" RELEASE=failure MERGE_BACK=success ISSUE="$stuck" report
check "in the same issue the next day" wrote '^issue edit 5 .*nothing was published'
tells "${ready[@]}" RELEASE=failure MERGE_BACK=success ISSUE="$stuck" ISSUE_BY=someone report
check "not in one somebody else opened" wrote '^issue create'
refute "whether something was published is never guessed" tells "${ready[@]}" RELEASE=failure MERGE_BACK=success API_DOWN=matching-refs report
check "so no issue says it" test ! -s "$WROTE"
refute "nor for an undo" tells UNDO=v1.0.0 "${ready[@]}" KIND=undo RELEASE=failure MERGE_BACK=success API_DOWN=matching-refs report
check "which opens none either" test ! -s "$WROTE"
git tag -a v1.1.0 -m "Released automatically"
tells "${ready[@]}" RELEASE=failure ON_GITHUB=v1.0.0 ON_AUR=1.0.0-1 MERGE_BACK=success report
refute "a tag without its GitHub release isn't called unpublished" wrote 'nothing was published'
check "but stopped halfway, and where" wrote 'stopped halfway.*never reached the AUR package scratch-bin, the GitHub release'
tells "${ready[@]}" RELEASE=failure AUR_SAYS=error MERGE_BACK=success report
check "an AUR that is down doesn't keep the issue from opening" wrote "^issue create --title $stuck .*the AUR couldn't be read"
tells PLAN=success ACTION=none BASE=v1.1.0 REASON="nothing" AUR_SAYS=error ISSUE="$stuck" report
check "nor is that issue closed then" wrote "^issue edit 5 .*the AUR couldn't be read"
tells "${ready[@]}" RELEASE=failure ON_AUR=1.0.0-1 MERGE_BACK=success report
check "a failed AUR push says what is missing" wrote 'never reached the AUR package scratch-bin\.'
tells "${ready[@]}" RELEASE=success MERGE_BACK=success report
check "an ordinary release that went well opens no issue" test ! -s "$WROTE"
tells "${ready[@]}" RELEASE=success MERGE_BACK=success ISSUE="$stuck" report
check "and closes the one that was open" wrote '^issue close 5'
tells "${ready[@]}" RELEASE=success MERGE_BACK=failure report
check "a release that isn't back on main asks for the owner" wrote "^issue create --title $stuck "
tells "${ready[@]}" ACTION=merge-back RELEASE=skipped MERGE_BACK=success ISSUE="$stuck" report
check "until a later run brings it back" wrote '^issue close 5'
tells "${ready[@]}" KIND=security RELEASE=success MERGE_BACK=success report
check "a security release says so" wrote '^issue create --title Scratch 1.1.0 was released automatically'
tells PLAN=failure ACTION= BASE= report
check "a broken check asks for the owner" wrote "^issue create --title $stuck "
undone="An undo needs you"
tells UNDO=v1.0.0 PLAN=failure ACTION= BASE= TAG= RELEASE=skipped report
check "an undo that can't be planned asks for the owner" wrote "^issue create --title $undone "
check "and says how to run it again" wrote 'gh workflow run security-release.yml -f undo=v1.0.0'
tells UNDO=v1.0.0 "${ready[@]}" KIND=undo VERSION=1.1.1 TAG=v1.1.1 RELEASE=skipped MERGE_BACK=success report
check "so does one that fails its checks" wrote "^issue create --title $undone "
refute "without a promise that it runs again by itself" wrote 'The next daily run tries again'
tells PLAN=success ACTION=none BASE=v1.1.0 REASON="nothing" ISSUE="$undone" report
refute "a later run doesn't close that" wrote '^issue close'
tells UNDO=v1.0.0 "${ready[@]}" KIND=undo RELEASE=failure ON_AUR=1.0.0-1 MERGE_BACK=success report
check "an undo that has its tag is finished by the next run" wrote "^issue create --title $stuck .*stopped halfway"
workflow="$scripts/../workflows/security-release.yml"
# shellcheck disable=SC2016 # GitHub's syntax
check "the workflow tells the report about the undo" grep -qF 'UNDO: ${{ inputs.undo }}' <(sed -n '/^  report:/,$p' "$workflow")
# shellcheck disable=SC2016
check "and never pushes the release commit any other way" test "$(grep -c 'security_release.sh carry "$SHA"' "$workflow") $(grep -c 'refs/heads/security-release' "$workflow")" = "1 0"
tells PLAN=success ACTION=hold REASON="Because." report
check "a held release says why, and links our own pull request" wrote 'Because. The release pull request is ours\.'
tells PLAN=success ACTION=none BASE=v1.1.0 REASON="nothing" ISSUE="$stuck" report
check "nothing to release closes the issue" wrote '^issue close 5'
tells PLAN=success ACTION=none BASE=v1.1.0 REASON="nothing" ON_AUR=1.0.0-1 ISSUE="$stuck" report
refute "not while the AUR has an older version" wrote '^issue close'
tells PLAN=success ACTION=none BASE=v1.1.0 REASON="nothing" ON_GITHUB=v1.0.0 ISSUE="$stuck" report
refute "nor while GitHub has no release of it" wrote '^issue close'
change="A change needs your yes"
export ASKS=""
tells MAJOR=true VERSION=2.0.0 CHECKS=success ask
check "a major version asks for the owner's yes" wrote '^issue create --title A major version needs your yes --body Scratch 2.0.0 '
check "with the pull request to merge" wrote 'open ours and tap Merge'
refute "without a warning" wrote 'Wait with that'
check "and security fixes that go on" wrote 'Security fixes still go out on their own'
git tag -a v1.9.9 -m "Released automatically" -m "Undoes: v1.1.0"
tells MAJOR=true VERSION=2.0.0 CHECKS=success ask
refute "which after an undo they don't" wrote 'Security fixes still go out'
check "as it says" wrote 'paused, security fixes included, because v1.9.9 undid a release'
git tag -d v1.9.9 > /dev/null
tells MAJOR=true VERSION=2.0.0 CHECKS=failure ask
check "also when its checks failed, and says so" wrote 'Wait with that:.* its checks .failed'
tells MAJOR=unknown VERSION= ISSUE="A major version needs your yes" ask
check "and leaves the question while another release is on its way" test ! -s "$WROTE"
tells MAJOR=false VERSION=1.1.0 ISSUE="A major version needs your yes" ask
check "and stops asking once it is settled" wrote '^issue close 5'
tells MAJOR=false ASKS="a register" VERSION=1.1.0 CHECKS=success ask
check "a change that asks first asks for the owner's yes" wrote "^issue create --title $change --body Scratch 1.1.0 needs your yes: a register"
check "with the pull request to merge too" wrote 'open ours and tap Merge'
tells MAJOR=false ASKS="a register" VERSION=1.1.0 CHECKS=failure ISSUE="$change" ask
check "in the same issue, with a warning when its checks failed" wrote '^issue edit 5 .*a register'
check "which says so" wrote 'Wait with that:.* its checks .failed'
tells MAJOR=false ASKS="a register" VERSION=1.1.0 CHECKS=success ISSUE="A major version needs your yes" ask
check "a major version that became an ordinary one is settled" wrote '^issue close 5'
tells MAJOR=true ASKS="a register" VERSION=2.0.0 CHECKS=success ISSUE="$change" ask
check "and the other way round" wrote '^issue close 5'
check "with one question for both" wrote '^issue create --title A major version needs your yes .*has a breaking change and needs your yes for more (a register)'
tells MAJOR=false VERSION=1.1.0 ISSUE="$change" ask
check "nothing is asked once the change is gone" wrote '^issue close 5'
tells MAJOR=unknown VERSION= ISSUE="$change" ask
check "nor changed while another release is on its way" test ! -s "$WROTE"
# shellcheck disable=SC2016 # GitHub's syntax
check "the workflow passes the reason on" grep -qF 'ASKS: ${{ steps.prepare.outputs.asks }}' "$scripts/../workflows/release-pr.yml"

project
git reset --quiet --hard v1.0.0
echo more >> README.md
git commit --quiet -am "docs: more"
run release_pr.sh
check "docs alone prepare no release" says ready false
run security_release.sh plan
check "and release nothing" says reason "nothing that ships has changed since v1.0.0"

# Another layout: the shipped crate in a folder, one more with a lockfile of its
# own, the version in a third place, no AUR package, and a last release from
# before there was a changelog.
spread() {
  project
  rm -r .git README.md host gas src/feature.rs 2> /dev/null || true
  mkdir host
  mv Cargo.toml Cargo.lock src host/
  cp -R host gas
  sed -i 's/^name = "scratch"/name = "gas"/' gas/Cargo.toml gas/Cargo.lock
  echo 'cfg-if = "1"' >> gas/Cargo.toml
  cargo update --quiet --workspace --manifest-path gas/Cargo.toml
  cargo update --quiet --manifest-path gas/Cargo.toml -p cfg-if --precise 1.0.0
  echo 'app 1.0.0, of 9.1.0.0' > app.txt
  cat >> .github/scripts/release_config.sh <<'CONFIG'
MANIFEST=host/Cargo.toml SHIPPED_CRATE=host/Cargo.toml OTHER_CRATES=(gas/Cargo.toml) OTHER_TARGET=aarch64-linux-android
AUR_PACKAGES=() VERSIONED_DOCS=()
also_version() { sed -i "s/^app [^,]*/app $2/" "$1/app.txt"; }
CONFIG
  mv CHANGELOG.md "$work/changelog"
  cargo update --quiet --manifest-path host/Cargo.toml -p itoa --precise 1.0.5
  cargo update --quiet --manifest-path gas/Cargo.toml -p itoa --precise 1.0.5
  git init --quiet --initial-branch main
  git config user.useConfigOnly true
  git add -A
  git commit --quiet -m "feat: first"
  GIT_COMMITTER_DATE=${RELEASED:-$(date -u +%FT%TZ)} git tag -a v1.0.0 -m "Scratch 1.0.0"
  sed 's/^## \[1/## Unreleased\n\n- Later.\n\n&/' "$work/changelog" > CHANGELOG.md
  git add -A
  git commit --quiet -m "docs: a changelog"
}
# What only the other crate has: cfg-if, at 1.0.0 with a vulnerability.
update_cfg_if() {
  cargo update --quiet --manifest-path gas/Cargo.toml -p cfg-if --precise 1.0.3
  git commit --quiet -am "fix(deps): update cfg-if"
}
update_itoa() { # CRATE
  cargo update --quiet --manifest-path "$1/Cargo.toml" -p itoa --precise 1.0.10
  git commit --quiet -am "fix(deps): update itoa in $1"
}

spread
update_itoa gas
run security_release.sh plan
sha=$(value sha)
check "an update in the other lockfile is released" says tag v1.0.1
check "and named" test "$(cat "$work/plan/updates")" = "itoa 1.0.10"
check "every place with the version has the new one" test "$(git show "$sha:host/Cargo.toml" | sed -n 3p) $(git show "$sha:app.txt")" = 'version = "1.0.1" app 1.0.1, of 9.1.0.0'

sed -i 's|gas/Cargo.toml|gaz/Cargo.toml|' .github/scripts/release_config.sh
refute "a crate that isn't there is an error, not a clean audit" env OUT="$work/plan" .github/scripts/security_release.sh plan

spread
update_itoa host
AUDITS="$work/audits" run security_release.sh plan
check "the crate in the folder is released" says tag v1.0.1
check "the other one is audited for the platform it is built for" test "$(grep 'gas/Cargo.toml.* check advisories' "$work/audits" | grep -o -- '--target=[^ ]*' | sort -u)" = --target=aarch64-linux-android
check "and the first one for its own" test "$(grep 'host/Cargo.toml.* check advisories' "$work/audits" | grep -o -- '--target=[^ ]*' | sort -u | paste -sd' ')" = "--target=aarch64-unknown-linux-gnu --target=x86_64-unknown-linux-gnu"
BAD_CRATE=cfg-if BAD_PATCH=0 run security_release.sh plan
check "a vulnerability that the other crate has had before doesn't hold a release" says tag v1.0.1
BAD_LICENSE=1 BAD_LICENSE_IN=gas/ run security_release.sh plan
check "a license cargo-deny refuses there does" because 'cargo-deny refuses'
update_cfg_if
BAD_CRATE=cfg-if BAD_FROM=3 run security_release.sh plan
check "so does a vulnerability that is new there" because "main has a vulnerability that v1.0.0 doesn't: cfg-if RUSTSEC-0000-0002"

RELEASED="" spread
update_cfg_if
BAD_CRATE=cfg-if BAD_PATCH=0 run security_release.sh plan
check "a fix there goes out the same day" says tag v1.0.1
git commit --quiet --allow-empty -m "feat!: new config"
BAD_CRATE=cfg-if BAD_PATCH=0 run security_release.sh plan
check "one that only a major version has is held" says action hold
check "and the reason names it and says what to do" because 'RUSTSEC-0000-0001 in cfg-if 1.0.0.*The fix is in 2.0.0, which is a major version. Merge the release pull request'
run security_release.sh plan
check "without a fix in it the major version just waits" says action none
run release_pr.sh
merge_release_pr
MERGED_COMMIT=$merged run security_release.sh plan
check "the owner's merge is found by the version in the folder" says tag v2.0.0

RELEASED="" spread
sed -i 's/^itoa = "1"/itoa = "0.4"/' gas/Cargo.toml
cargo update --quiet --workspace --manifest-path gas/Cargo.toml
git commit --quiet -am "fix(deps): another itoa"
BAD_PATCH=12 run security_release.sh plan
check "a version with the same vulnerability is no fix there either" says action none

RELEASED="" spread
echo '// unreleased' > host/src/feature.rs
git add -A
git commit --quiet -m "feat: unreleased work"
update_itoa host
update_itoa gas
export BAD_PATCH=7
run security_release.sh plan
sha=$(value sha)
check "a fix for the crate in the folder is released alone" says kind security
check "as the next patch version" says tag v1.0.1
check "with its own lockfile updated" itoa_in "$sha" 1.0.10 host/Cargo.lock
check "and the other one left as it was" itoa_in "$sha" 1.0.5 gas/Cargo.lock
refute "without the unreleased feature" git cat-file -e "$sha:host/src/feature.rs"
check "the first changelog lists both releases, and nothing unreleased" test "$(git show "$sha:CHANGELOG.md" | grep -E '^(##|-)' | paste -sd'|')" = "## [1.0.1] - now|- Automatic.|## [1.0.0] - 2026-01-01|- First."
git tag -a v1.0.1 -F "$work/plan/tag.txt" "$sha"
run security_release.sh merge-back v1.0.1
check "main takes it back" test "$(sed -n 3p host/Cargo.toml) $(cat app.txt) $(grep -c '^- Later' CHANGELOG.md)" = 'version = "1.0.1" app 1.0.1, of 9.1.0.0 1'
run security_release.sh plan
check "a fix in the other lockfile takes all of main, without waiting a week" says tag v1.1.0
BAD_PATCH=12 run security_release.sh plan
check "but not while main has none" says action none
unset BAD_PATCH
run security_release.sh undo v1.0.0
check "a release without a changelog can be shipped again" says tag v1.0.2
check "with every release listed" test "$(git show "$(value sha):CHANGELOG.md" | grep -c '^## \[')" = 3
tells "${ready[@]}" KIND=security VERSION=1.0.1 TAG=v1.0.1 RELEASE=success MERGE_BACK=success report
check "the owner hears of a security release without the AUR" wrote '^issue create --title Scratch 1.0.1 was released'
refute "which has no part in it" wrote 'AUR'
tells "${ready[@]}" TAG=v1.0.9 RELEASE=skipped MERGE_BACK=skipped report
refute "nor in a release that failed" wrote 'AUR'

check "the scripts make their temporary folders in TMPDIR" test -n "$(ls "$work/tmp")"
refute "and name no fixed one" grep -nF /tmp "$scripts"/{release_lib,release_config,security_release,release_pr,release_issues,bring_back,check_branch}.sh

echo
if ((failures)); then echo "$failures check(s) failed" >&2; exit 1; fi
echo "all checks passed"
