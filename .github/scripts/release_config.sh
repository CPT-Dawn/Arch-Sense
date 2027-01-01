# shellcheck shell=bash disable=SC2034
# What is particular to Arch-Sense in an automatic or prepared release.
# Sourced by release_lib.sh.

APP=Arch-Sense
SHIPPED_CRATE=Cargo.toml
BUILD_WORKFLOW=release.yml
# The AUR packages a release updates. linuwu-sense-dkms-git isn't one:
# aur-linuwu.yml publishes it, each time the owner approves a new upstream commit
# or a change to its packaging.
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
    if [ -s "$3" ]; then printf '\n- **Dependencies:** updated %s.\n' "$(cat "$3")"; fi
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
# new files too, except these: they only draw. test_ask_first.sh fails when one
# of them can do more. src/ui/list.rs and src/ui/mod.rs aren't here, because they
# record which setting a mouse click changes.
HARMLESS=(src/theme.rs src/ui/{cards,doctor,experimental,footer,header,overlay,preview,unsupported}.rs)
# The crates that talk to the hardware, and the direct dependencies that don't.
# test_ask_first.sh fails on a dependency that is in neither.
HARDWARE_CRATES=(rusb libusb1-sys)
OTHER_DEPENDENCIES=(anyhow clap crossterm ratatui serde serde_json tempfile signal-hook)

# Prints why HEAD needs the owner's yes although it isn't a major version, and
# nothing when it doesn't. BASE is the last release.
ask_first() { # BASE
  local base=$1 pkgbuild=packaging/aur/arch-sense/PKGBUILD path changed paths=(.)
  for path in "${UNSHIPPED[@]}" "${HARMLESS[@]}" Cargo.toml Cargo.lock "$pkgbuild"; do
    paths+=(":(exclude,glob)$path" ":(exclude,glob)$path/**")
  done
  changed=$(
    # A file that moves counts at both places.
    git diff --name-only --no-renames "$base" HEAD -- "${paths[@]}"
    if [ "$(recipe "$base:$pkgbuild")" != "$(recipe "HEAD:$pkgbuild")" ]; then echo "$pkgbuild"; fi
    if [ "$(manifest "$base:Cargo.toml")" != "$(manifest HEAD:Cargo.toml)" ]; then echo Cargo.toml; fi
    for path in "${HARDWARE_CRATES[@]}"; do
      if [ "$(locked_crate "$base:Cargo.lock" "$path")" != "$(locked_crate HEAD:Cargo.lock "$path")" ]; then echo "the crate $path"; fi
    done
  )
  [ -n "$changed" ] || return 0
  echo "it changes what controls the laptop's hardware or gives access to it, and no check has tried that on a laptop. Changed: $(listed <<< "$changed")"
}

# A PKGBUILD without what every release changes: the version and the checksums.
# The packaged files count themselves. The tarball's address is left out only in
# its two known forms, the attached file and GitHub's archive of the tag.
# shellcheck disable=SC2016 # the PKGBUILD expands these
recipe() { # REVISION:PATH
  git show "$1" | sed -E '/^#/d; /^pkg(ver|rel)=/d; /^sha256sums=\(/{:sums;/\)/!{N;b sums};d}' |
    grep -vxF -e '  "$pkgname-$pkgver.tar.gz::$url/releases/download/v$pkgver/$pkgname-$pkgver.tar.gz"' \
      -e '  "$pkgname-$pkgver.tar.gz::$url/archive/v$pkgver.tar.gz"'
}

# Cargo.toml without its dev-dependencies, which never ship, and without its
# version numbers: the package's own and those of its dependencies. Cargo.lock
# says which version of a hardware crate ships.
manifest() { # REVISION:PATH
  git show "$1" | awk '
    /^[[:space:]]*#/ { next }
    /^\[/ { section = $0 }
    section ~ /dev-dependencies[].]/ { next }
    section == "[package]" { sub(/^version = "[^"]*"$/, "version") }
    section ~ /dependencies[].]/ {
      if (/^[A-Za-z0-9_-]+ = "[^"]*"$/) sub(/"[^"]*"/, "")
      gsub(/(^|[{, ])version = "[^"]*"/, " version")
    }
    { print }'
}

# The version, source and checksum of CRATE in a lockfile.
locked_crate() { # REVISION:PATH CRATE
  git show "$1" | awk -v crate="$2" '
    /^\[\[/ { on = 0 }
    $0 == "name = \"" crate "\"" { on = 1 }
    on && /^(name|version|source|checksum) = /'
}
