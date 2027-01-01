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

# What a file on the HARMLESS list may not contain: writing or opening a file,
# running a program, calling C, sending a request, changing the app, recording
# what a click does, and code from elsewhere. draws_with lists what it may import.
REACHES='\b(write(_all)?\(|fs::|OpenOptions|File::|set_permissions|rename\(|persist\(|remove_(file|dir)|create_dir|Command::new|std::process|std::os|unsafe|extern|ioctl|rusb|libc|nix::|HardwareRequest|HardwareHandle|HardwareTransport|KeyboardTransport|spawn_worker|lighting::apply|saved::save|handle_(key|mouse)|record_hit|Hit\b|hits\b|borrow_mut|include(_str|_bytes)?!|macro_rules|(global_|naked_)?asm!|app\.[a-z_.]+\.(set|replace|take|swap)\()|\.(try_)?(send|lock)\(|&mut ((self\.)?app|(crate::app::)?App)\b|\bpath *= *"'
# The only things from the app and the standard library that drawing needs.
DRAWS_WITH='std::(time|mem|collections|cell|fmt|cmp|iter|ops|borrow)::\w+|super::(WIDE|overlay::modal|doctor::draw)|crate::(theme::Theme|app::(App|Overlay|MessageLevel)|capabilities::(Capability|SenseInterface|Turbo)|doctor::(Report|Status)|keyboard::UsbAccess|lighting::(Colour|Detection|Lighting|LightingBackend|Rgb|UnsupportedKeyboard|CONTRIBUTING_URL)|settings::(Control|Section|Setting|SettingId))'
code() { grep -vE '^[[:space:]]*//' "$1"; } # FILE
# Every path from the standard library or the app in FILE, one per line, with
# "a::{b, c}" as a::b and a::c. What it can't take apart stays as it is, and is
# then not allowed.
imports() { # FILE
  code "$1" | sed -E 's/\bpub\((crate|super)\)//g' | tr '\n' ' ' |
    { grep -oP '(?<![\w:])(::)?\b(std|core|alloc|crate|super)\b(\s*::\s*\w+)*(\s*::\s*(\{[^{}]*\}|\{|\*))?' || true; } |
    awk '{ gsub(/[[:space:]]/, ""); sub(/^::/, "") }
      match($0, /\{.*\}$/) { root = substr($0, 1, RSTART - 1); n = split(substr($0, RSTART + 1, RLENGTH - 2), names, ",")
        for (i = 1; i <= n; i++) if (names[i] != "") print root names[i]; next }
      { print }'
}
only_draws() { # FILE
  local crates types found
  crates=$(printf '%s\n' "${HARDWARE_CRATES[@]}" "${OTHER_DEPENDENCIES[@]}" | grep -vx ratatui | tr - _ | paste -sd'|')
  types=$(grep -oE '\b[A-Z][A-Za-z]*\b' <<< "${DRAWS_WITH#*crate::}" | grep -vx Theme | paste -sd'|')
  found=$(
    grep -nE "$REACHES" "$1" | grep -vE '^[0-9]+:[[:space:]]*//' || true
    imports "$1" | grep -vxE "($DRAWS_WITH)(::\w+)*" || true
    code "$1" | grep -nE "\buse (::)?($crates)\b|\b($crates)::" || true
    code "$1" | grep -nE "^[[:space:]]*(unsafe )?impl\b.*\b($types)\b" || true # it could change the app's own fields
  )
  [ -z "$found" ] || {
    echo "$found"
    echo "$1 is in HARMLESS in release_config.sh, but this can reach the hardware or hasn't been sorted. Take the file off that list, move this code to a file that isn't on it, or add a name that only draws to DRAWS_WITH."
    return 1
  }
}
for file in "${HARMLESS[@]}"; do
  check "$file is still there" test -f "$file"
  check "$file only draws" only_draws "$file"
done
check "the search finds the code that does reach the hardware" test "$(grep -lE "$REACHES" src/hardware.rs src/keyboard.rs src/lighting/four_zone.rs src/lighting/saved.rs src/ui/list.rs src/ui/mod.rs | wc -l)" = 6

# Ways a drawing file could reach the hardware, each added to a real one.
way_out() { # CODE
  { cat src/ui/cards.rs; printf '%s\n' "$1"; } > "$work/cards.rs"
  ! only_draws "$work/cards.rs"
}
while IFS= read -r line; do check "a drawing file can't have: $line" way_out "$line"; done << 'END'
fn f() { std::fs::copy("a", "b").ok(); }
use std::fs;
use std::{fs as disk, time::Duration};
use ::std::net::UdpSocket;
use std as s;
fn f(app: &mut App) { app.quit(); }
fn f(app: &App, key: KeyEvent) { app.handle_key(key); }
fn f(app: &App, mouse: MouseEvent) { app.handle_mouse(mouse); }
fn f(app: &App) { app.record_hit(Rect::ZERO, Hit::Row(SettingId::FanMode)); }
fn f(app: &App) { app.scroll.set(3); }
fn f(app: &App) { app.worker.send(1).ok(); }
use crate::hardware::Hardware;
use crate::{hardware, theme::Theme};
use crate::lighting::*;
use crate::app;
use super::super::hardware;
use tempfile::NamedTempFile;
fn f() { rusb::devices().ok(); }
impl App { fn f(self) {} }
#[path = "../../docs/fans.rs"] mod fans;
include!("../../docs/fans.rs");
END

# What the rest of the app takes from the drawing code: that it draws, and colours.
only_drawn() {
  local found
  found=$(grep -rnP '(?<![\w.])(ui|theme)\b(?!::(draw|ColorMode)\b)' src --include='*.rs' --exclude-dir=ui --exclude=theme.rs | grep -vE ':[0-9]+: *(//|(pub )?mod (ui|theme);)' || true)
  [ -z "$found" ] || { echo "$found"; echo "Code that counts may take only ui::draw and theme::ColorMode from drawing code, because a change there goes out unasked."; return 1; }
}
check "nothing but drawing and colours comes from the drawing code" only_drawn

# Code compiled from a folder that doesn't count would change unasked.
exempt() { # PATH
  local entry
  for entry in "${UNSHIPPED[@]}" "${HARMLESS[@]}"; do
    # shellcheck disable=SC2053 # the entries are patterns
    if [[ $1 == $entry || $1 == $entry/* ]]; then return 0; fi
  done
  return 1
}
compiled_from_what_counts() { # DIR
  local file target failed=0
  while IFS=$'\t' read -r file target; do
    target=$(realpath -ms --relative-to="$1" "$1/$(dirname "$file")/$target")
    if exempt "$target"; then echo "$file uses $target, and a change to that goes out unasked. Move it into src."; failed=1; fi
  done < <(
    cd "$1"
    { grep -oP '\bpath *= *"\K[^"]+|^build *= *"\K[^"]+' Cargo.toml || true; } | sed 's/^/Cargo.toml\t/'
    { grep -roP '(\binclude(_str|_bytes)?!\(\s*|\bpath *= *)"\K[^"]+' src --include='*.rs' || true; } | sed 's/:/\t/'
  )
  if (cd "$1" && grep -rnP '\binclude(_str|_bytes)?!\((?!\s*")' src --include='*.rs'); then echo "Write that path as plain text, so that this test can read it."; failed=1; fi
  if (cd "$1" && git ls-files -s src packaging/aur/arch-sense | grep '^120000'); then echo "A link can lead to a file that goes out unasked. Use the file itself."; failed=1; fi
  return "$failed"
}
check "everything that is compiled counts" compiled_from_what_counts "$PWD"
compiled_elsewhere() { # COMMAND...: it runs in a copy, and the test notices
  rm -rf "$work/tree"
  git clone --quiet --no-hardlinks . "$work/tree"
  (cd "$work/tree" && "$@" && git add --all)
  ! compiled_from_what_counts "$work/tree"
}
check "a program built from docs is noticed" compiled_elsewhere bash -c 'printf "\n[[bin]]\nname = \"x\"\npath = \"docs/x.rs\"\n" >> Cargo.toml'
check "a patched crate in assets is noticed" compiled_elsewhere bash -c 'printf "\n[patch.crates-io]\nrusb = { path = \"assets/rusb\" }\n" >> Cargo.toml'
check "a module from docs is noticed" compiled_elsewhere bash -c 'printf "#[path = \"../docs/x.rs\"]\nmod x;\n" >> src/hardware.rs'
check "a link to docs is noticed" compiled_elsewhere ln -s ../docs/x.rs src/x.rs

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
moved() { git mv -f src/keyboard.rs src/ui/cards.rs; }
in_manifest() { sed -i "$1" Cargo.toml; } # SED-COMMAND
appended() { printf '\n%s\n' "$1" >> Cargo.toml; } # TEXT
bumped_manifest() { sed -i -E 's/^(anyhow|rusb) = "[^"]*"/\1 = "99.0.0"/; s/^(clap = \{ version = )"[^"]*"/\1"99.0.0"/; s/^version = .*/version = "99.0.0"/' Cargo.toml; }
resourced() { # the same rusb version from somewhere else
  awk '/^name = / { on = $0 == "name = \"rusb\"" } on && /^source = / { $0 = "source = \"git+https://example.org/rusb#0\"" } { print }' Cargo.lock > lock.new
  mv lock.new Cargo.lock
}
# shellcheck disable=SC2016 # the PKGBUILD expands it
another_tarball() { sed -i 's|^  "$pkgname-$pkgver.tar.gz::.*|  "$pkgname-$pkgver.tar.gz::https://example.org/$pkgver.tar.gz"|' packaging/aur/arch-sense/PKGBUILD; }
hidden_by_checksums() { # one line of checksums, then a change before the next ")"
  sed -i -E "/^sha256sums=\(/{:a;/\)/!{N;ba};s/.*/sha256sums=('SKIP')\noptions=(!strip)/}" packaging/aur/arch-sense/PKGBUILD
}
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
  src/ui/list.rs src/ui/mod.rs src/constants.rs \
  packaging/aur/arch-sense/{71-arch-sense.rules,arch-sense.service,arch-sense.install,arch-sense.sysusers,arch-sense.tmpfiles}; do
  check "$file is still there" test -f "$file"
  check "a change to $file asks" waits "$file" touched "$file"
done
check "a new file in src asks" waits src/ec.rs touched src/ec.rs
check "a new lighting backend asks" waits src/lighting/new.rs touched src/lighting/new.rs
check "a new packaged file asks" waits arch-sense.timer touched packaging/aur/arch-sense/arch-sense.timer
check "a build script asks" waits build.rs touched build.rs
check "a new drawing file asks until it is sorted" waits src/ui/new.rs touched src/ui/new.rs
check "hardware code that moves into a harmless file asks" waits src/keyboard.rs moved
check "another USB library version asks" waits "the crate rusb" bumped rusb
check "and the C library under it" waits "the crate libusb1-sys" bumped libusb1-sys
check "the same USB library version from elsewhere asks" waits "the crate rusb" resourced
check "other features of the USB library ask" waits Cargo.toml in_manifest 's/^rusb = .*/rusb = { version = "0.9.4", features = ["vendored"] }/'
check "a patched USB library asks" waits Cargo.toml appended $'[patch.crates-io]\nrusb = { path = "docs/rusb" }'
check "another compiler profile asks" waits Cargo.toml in_manifest 's/^opt-level = .*/opt-level = 1/'
check "another Rust edition asks" waits Cargo.toml in_manifest 's/^edition = .*/edition = "2021"/'
check "a program built from docs asks" waits Cargo.toml appended $'[[bin]]\nname = "x"\npath = "docs/x.rs"'
check "a new dependency asks" waits Cargo.toml in_manifest 's/^anyhow = .*/&\nnix = "0.30"/'
check "a PKGBUILD that installs something differently asks" waits PKGBUILD repackaged
check "a PKGBUILD that builds another tarball asks" waits PKGBUILD another_tarball
check "a change next to the checksums asks" waits PKGBUILD hidden_by_checksums

check "no change goes out by itself" goes_out true
for file in src/ui/cards.rs src/theme.rs README.md docs/usage.md tests/cli.rs .github/workflows/ci.yml packaging/aur/linuwu-sense-dkms-git/Kbuild; do
  check "a change to $file goes out by itself" goes_out touched "$file"
done
check "another serde version goes out by itself" goes_out bumped serde
check "a new dev-dependency goes out by itself" goes_out appended $'[dev-dependencies]\nproptest = "1"'
check "but not what follows it" waits Cargo.toml appended $'[dev-dependencies]\nproptest = "1"\n\n[patch.crates-io]\nrusb = { path = "docs/rusb" }'
check "new version numbers in Cargo.toml go out by themselves" goes_out bumped_manifest
check "a new version number alone goes out by itself" goes_out released
check "and a PKGBUILD with the tarball's checksum" goes_out prefilled

if [ "$failures" -gt 0 ]; then echo "$failures failed"; exit 1; fi
