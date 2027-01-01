# shellcheck shell=bash disable=SC2034
# What is particular to Arch-Sense in an automatic or prepared release.
# Sourced by release_lib.sh.

APP=Arch-Sense
SHIPPED_CRATE=Cargo.toml
BUILD_WORKFLOW=release.yml
# The AUR packages a release updates. linuwu-sense-dkms-git follows upstream by
# itself, and aur-linuwu.yml publishes a change to its packaging once the owner
# approves it.
AUR_PACKAGES=(arch-sense)
VERSIONED_DOCS=(packaging/aur/arch-sense/PKGBUILD)
# Changes to these never reach the arch-sense package.
UNSHIPPED=(.github .op .gitignore LICENSE tests docs assets demo '*.md' deny.toml packaging/check.sh packaging/aur/arch-sense/check.sh packaging/aur/arch-sense/.gitignore packaging/aur/linuwu-sense-dkms-git)
KEEP_UNRELEASED=no

release_subject() { echo "chore(release): v$1"; }

# The changelog section of an automatic release. FIXES holds one advisory per
# line: id, title, crate, old version, new version. Empty when undoing.
automatic_section() { # VERSION FIXES
  echo "## [$1] - $(date -u +%F)"
  echo
  if [ ! -s "$2" ]; then
    echo "${BAD:?} is withdrawn: this is ${GOOD:?} again."
    return
  fi
  echo "An automatic security release; no config, CLI or file-location changes."
  echo
  awk -F'\t' '{ printf "- **Security:** %s moves to %s (%s: %s).\n", $3, $5, $1, $2 }' "$2"
}

# The section of an ordinary release: what Unreleased says, else the updates.
prepared_section() { # VERSION UNRELEASED UPDATES
  echo "## [$1] - $(date -u +%F)"
  echo
  if [ -s "$2" ]; then
    cat "$2"
  else
    echo "A maintenance release; no config, CLI or file-location changes."
    echo
    echo "- **Dependencies:** updated $(cat "$3")."
  fi
}

# This changelog keeps no link per version.
link_changelog() { :; } # FILE NEW PREVIOUS

# What makes a release a major one besides a breaking commit: returns 0 for yes
# and 1 for no, and anything else stops the release. BASE is the last release,
# HEAD is main. Arch-Sense has no such rule.
also_major() { false; } # BASE

# A release that changes what Arch-Sense does to the hardware waits for the
# owner, because no check here runs on a laptop. Everything that ships counts,
# new files too, except these: they only draw or hold text. test_ask_first.sh
# fails when one of them writes, opens or runs anything.
HARMLESS=(src/ui src/theme.rs src/constants.rs)
# The crates that talk to the hardware, and the direct dependencies that don't.
# test_ask_first.sh fails on a dependency that is in neither.
HARDWARE_CRATES=(rusb libusb1-sys)
OTHER_DEPENDENCIES=(anyhow clap crossterm ratatui serde serde_json tempfile signal-hook)

# Prints why HEAD needs the owner's yes although it isn't a major version, and
# nothing when it doesn't. BASE is the last release.
ask_first() { # BASE
  local base=$1 pkgbuild=packaging/aur/arch-sense/PKGBUILD path changed crates paths=(.)
  for path in "${UNSHIPPED[@]}" "${HARMLESS[@]}" Cargo.toml Cargo.lock "$pkgbuild"; do
    paths+=(":(exclude,glob)$path" ":(exclude,glob)$path/**")
  done
  changed=$(
    # A file that moves counts at both places.
    git diff --name-only --no-renames "$base" HEAD -- "${paths[@]}"
    if [ "$(recipe "$base:$pkgbuild")" != "$(recipe "HEAD:$pkgbuild")" ]; then echo "$pkgbuild"; fi
    crates=$(IFS='|'; echo "${HARDWARE_CRATES[*]}")
    LC_ALL=C comm -3 <(git show "$base:Cargo.lock" | locked) <(git show HEAD:Cargo.lock | locked) |
      tr -d '\t' | sed -nE "s/^($crates)@.*/the crate \1/p"
  )
  [ -n "$changed" ] || return 0
  echo "it changes what controls the laptop's hardware or gives access to it, and no check has tried that on a laptop. Changed: $(listed <<< "$changed")"
}

# A PKGBUILD without what every release changes: the version, the tarball and its
# checksum. The other checksums change with their files, which count themselves.
recipe() { # REVISION:PATH
  git show "$1" | sed -E "/^#/d; /^pkg(ver|rel)=/d; /^sha256sums=\(/,/\)/d; /^  \"[$]pkgname-[$]pkgver\.tar\.gz::/d"
}
