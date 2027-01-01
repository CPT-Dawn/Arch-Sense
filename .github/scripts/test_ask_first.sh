#!/usr/bin/env bash
# Tests ask_first in release_config.sh: which changes to Arch-Sense make a
# release wait for the owner. Works on a copy of this commit. Needs cargo and jq.
#
#   test_ask_first.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
# shellcheck source=release_lib.sh
source .github/scripts/release_lib.sh

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
check() { # DESCRIPTION COMMAND...
  local what=$1
  shift
  if ("$@") > "$work/log" 2>&1; then echo "ok:   $what"; else echo "FAIL: $what"; sed 's/^/      /' "$work/log"; failures=$((failures + 1)); fi
}

# What could reach the hardware: writing or opening a file, running a program,
# calling C, and the types and functions that lead to one of those.
REACHES='\b(write(_all)?\(|OpenOptions|File::|set_permissions|rename\(|persist\(|remove_(file|dir)|create_dir|Command::new|std::process|std::os|unsafe|extern|ioctl|rusb|libc|nix::|HardwareRequest|HardwareHandle|HardwareTransport|KeyboardTransport|spawn_worker|lighting::apply|saved::save)'
harmless_files() { git ls-files -- "${HARMLESS[@]}"; }
only_draws() { # FILE
  if grep -nE "$REACHES" "$1"; then
    echo "$1 is in HARMLESS in release_config.sh, but this can reach the hardware. Take it off that list, or move this code to a file that isn't on it."
    return 1
  fi
}
while read -r file; do check "$file only draws or holds text" only_draws "$file"; done < <(harmless_files)
check "the search finds the code that does reach the hardware" test "$(grep -lE "$REACHES" src/hardware.rs src/keyboard.rs src/lighting/four_zone.rs src/lighting/saved.rs | wc -l)" = 4

sorted_out() {
  local name
  cargo metadata --no-deps --format-version 1 | jq -r '.packages[].dependencies[] | select(.kind != "dev") | .name' | while read -r name; do
    if ! printf '%s\n' "${HARDWARE_CRATES[@]}" "${OTHER_DEPENDENCIES[@]}" | grep -xF "$name" > /dev/null; then
      echo "$name is new. If it can reach the hardware, add it to HARDWARE_CRATES in release_config.sh, else to OTHER_DEPENDENCIES."
      return 1
    fi
  done
}
check "every dependency is sorted into hardware or not" sorted_out

# The kernel module's package has its own workflow, and the same rule.
gated() { # WORKFLOW
  if sed '/^  publish:/,$d' "$1" | grep -n AUR_SSH_PRIVATE_KEY; then
    echo "Only the publish job of $1 may use the AUR key, because that job waits for the owner."
    return 1
  fi
  if ! sed '1,/^  publish:/d' "$1" | grep -x '    environment: hardware-release'; then
    echo "The publish job of $1 has to wait for the owner in the environment hardware-release."
    return 1
  fi
}
check "the push of the kernel module's package waits for the owner" gated .github/workflows/aur-linuwu.yml
sed '/^    environment:/d' .github/workflows/aur-linuwu.yml > "$work/ungated.yml"
check "a push that doesn't wait is noticed" bash -c "$(declare -f gated)"'; ! gated "$1"' _ "$work/ungated.yml"

# One change at a time, each compared with this commit as the last release.
git clone --quiet --no-hardlinks . "$work/copy"
cd "$work/copy"
git config commit.gpgsign false
git checkout --quiet -B main
base=$(git rev-parse HEAD)
answer() { # COMMAND...: what ask_first says once COMMAND has changed the copy
  git reset --quiet --hard "$base"
  git clean --quiet -fd
  "$@"
  git add --all
  git commit --quiet --allow-empty --message change
  ask_first "$base"
}
waits() { # NAME COMMAND...: it asks, and names NAME
  local said name=$1
  said=$(answer "${@:2}")
  grep -qF -- "$name" <<< "$said" || { echo "it says '$said'"; return 1; }
}
goes_out() {
  local said
  said=$(answer "$@")
  [ -z "$said" ] || { echo "it says: $said"; return 1; }
}
touched() { mkdir -p "$(dirname "$1")"; echo "// changed" >> "$1"; }
moved() { git mv src/keyboard.rs src/ui/keyboard.rs; }
bumped() { # CRATE
  awk -v crate="$1" '/^name = / { on = $0 == "name = \"" crate "\"" } on && /^version = / { $0 = "version = \"99.0.0\"" } { print }' Cargo.lock > lock.new
  mv lock.new Cargo.lock
}
released() { prepare_release . 99.0.0 "$base"; }
prefilled() { .github/scripts/bump-pkgbuild.sh 99.0.0 "$(printf 'a%.0s' {1..64})" packaging/aur/arch-sense/PKGBUILD; }
# shellcheck disable=SC2016 # the PKGBUILD expands it
repackaged() { sed -i 's/-Dm644 "$srcdir\/71-arch-sense.rules"/-Dm666 "$srcdir\/71-arch-sense.rules"/' packaging/aur/arch-sense/PKGBUILD; }

OUT=$work/out
mkdir "$OUT"
base_tag=$(latest_tag)
git tag --force "$base_tag" > /dev/null # prepare_release reads the last release by name

# Fans, battery and Thermal Profile; which value and when; USB, HID and sysfs
# lighting; Boot Restore; every path; and what sets the access up.
for file in src/hardware.rs src/capabilities.rs src/models.rs src/settings.rs src/app.rs \
  src/keyboard.rs src/lighting/mod.rs src/lighting/four_zone.rs src/lighting/usb_hid.rs src/lighting/sunrex_usb.rs \
  src/lighting/saved.rs src/commands.rs src/cli.rs src/main.rs src/lib.rs src/machine.rs \
  packaging/aur/arch-sense/{71-arch-sense.rules,arch-sense.service,arch-sense.install,arch-sense.sysusers,arch-sense.tmpfiles}; do
  check "$file is still there" test -f "$file"
  check "a change to $file asks" waits "$file" touched "$file"
done
check "a new file in src asks" waits src/ec.rs touched src/ec.rs
check "a new lighting backend asks" waits src/lighting/new.rs touched src/lighting/new.rs
check "a new packaged file asks" waits arch-sense.timer touched packaging/aur/arch-sense/arch-sense.timer
check "a build script asks" waits build.rs touched build.rs
check "hardware code that moves to a harmless folder asks" waits src/keyboard.rs moved
check "another USB library version asks" waits "the crate rusb" bumped rusb
check "and the C library under it" waits "the crate libusb1-sys" bumped libusb1-sys
check "a PKGBUILD that installs something differently asks" waits PKGBUILD repackaged

check "no change goes out by itself" goes_out true
for file in src/ui/list.rs src/theme.rs README.md docs/usage.md tests/cli.rs .github/workflows/ci.yml packaging/aur/linuwu-sense-dkms-git/Kbuild; do
  check "a change to $file goes out by itself" goes_out touched "$file"
done
check "another serde version goes out by itself" goes_out bumped serde
check "a new version number alone goes out by itself" goes_out released
check "and a PKGBUILD with the tarball's checksum" goes_out prefilled

if [ "$failures" -gt 0 ]; then echo "$failures failed"; exit 1; fi
