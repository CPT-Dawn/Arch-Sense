# shellcheck shell=bash disable=SC2034
# What is particular to Arch-Sense in an automatic or prepared release.
# Sourced by release_lib.sh.

APP=Arch-Sense
SHIPPED_CRATE=Cargo.toml
BUILD_WORKFLOW=release.yml
# The AUR packages a release updates. linuwu-sense-dkms-git follows upstream by
# itself, and aur-linuwu.yml publishes it when its packaging changes.
AUR_PACKAGES=(arch-sense)
VERSIONED_DOCS=(packaging/aur/arch-sense/PKGBUILD)
# Changes to these never reach the arch-sense package.
UNSHIPPED=(.github .op docs assets demo '*.md' deny.toml packaging/check.sh packaging/aur/arch-sense/check.sh packaging/aur/arch-sense/.gitignore packaging/aur/linuwu-sense-dkms-git)
KEEP_UNRELEASED=no

release_subject() { echo "chore(release): v$1"; }

# Up to 2.1.2, a release's own changelog has headings like "## 2.1.2 (2026-12-31)".
# A release made from one of those gets today's, "## [2.1.2] - 2026-12-31".
bracket_headings() { sed -i -E 's/^## ([0-9]+\.[0-9]+\.[0-9]+) \(([0-9-]+)\)$/## [\1] - \2/' CHANGELOG.md; }

# The changelog section of an automatic release, run in that release's checkout.
# FIXES holds one advisory per line: id, title, crate, old version, new version.
# Empty when undoing.
automatic_section() { # VERSION FIXES
  bracket_headings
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
