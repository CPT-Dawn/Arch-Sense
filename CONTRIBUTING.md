# Contributing

Bug reports, ideas and pull requests are all welcome. Start with an [issue](https://github.com/CPT-Dawn/Arch-Sense/issues/new/choose), and paste your `arch-sense doctor` output if something is broken.

## Setup

You need Rust (stable, edition 2024) and `libusb`. No Acer laptop required:

```sh
git clone https://github.com/CPT-Dawn/Arch-Sense && cd Arch-Sense
cargo run --release -- --demo        # the full app on a simulated laptop
```

`--demo` and `arch-sense doctor` are safe anywhere. The plain TUI and `--apply` write to real hardware.

## Checks

CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) runs these on every push and pull request; run them before you open one:

```sh
cargo fmt --check
cargo clippy --all-targets --locked -- -D warnings
cargo test --locked
packaging/check.sh            # both AUR packages; add --build for makepkg
```

Tests run against fake hardware trees (`src/fixture`) and a recording keyboard, so they never touch your machine.

## Where things live

| Path | What's there |
| --- | --- |
| `src/` | The app |
| [GLOSSARY.md](GLOSSARY.md) | The project's vocabulary (Capability, Lighting Backend, Saved Lighting…) |
| [docs/adr](docs/adr) | The bigger design decisions and why |
| [packaging/aur](packaging/aur) | The AUR packages |
| [demo/arch-sense.tape](demo/arch-sense.tape) | The README demo |

## Re-recording the demo

The demo is recorded with [VHS](https://github.com/charmbracelet/vhs) on the simulated laptop. From the repo root:

```sh
cargo build --release
vhs demo/arch-sense.tape
ffmpeg -i assets/demo.mp4 -vf "fps=20,scale='min(2560,iw)':-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=256:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" -loop 0 assets/demo.gif
```

Keep the GIF under 8 MB.

## Support a new keyboard

Some keyboards can't be driven yet; the Jing-Mold per-key keyboards (`05af:766a` to `766e`) are the known examples. Adding one means learning how the keyboard is spoken to, and that takes **USB captures** from someone who owns it:

1. Run `lsusb` and `arch-sense doctor` and note the keyboard's `vendor:product` ID.
2. On Windows, install [Wireshark](https://www.wireshark.org/) with USBPcap and start capturing on the keyboard's USB hub.
3. In Acer's own software (PredatorSense / NitroSense), change one thing at a time: a static colour, then brightness, then each effect, speed and direction. Write down what you changed and when.
4. Open an issue with the `lsusb` line, the Doctor output, the capture files (`.pcapng`) and your notes.

That's how the USB HID support came to be: [ph16-71-rgb](https://github.com/Order52/ph16-71-rgb) documented the PH16-71's packets, and Arch-Sense speaks them.

### Test the experimental Sunrex USB backend

The Predator PH16-72's Jing-Mold `05af:666a` has an experimental Lighting Backend built from a decompiled Windows driver, not from captures. If you own one, change a few effects, colours and the direction in Arch-Sense, then post what the keyboard did and your `arch-sense doctor` output on [issue #3](https://github.com/CPT-Dawn/Arch-Sense/issues/3). A report that nothing lights up helps as much as one that everything works. [docs/hardware.md](docs/hardware.md#sunrex-usb-experimental) has the protocol.

## Releases

Releases go out by themselves. [`security-release.yml`](.github/workflows/security-release.yml) runs after every audit of `main`, daily at least, and releases the first of these that applies:

| What | When | What is in it |
| --- | --- | --- |
| The last release has a known vulnerability, and `main` has the fix | The same day | The last release with only the vulnerable crates updated |
| The last release is tagged, but GitHub or the AUR doesn't have it | In the next run | The same commit again |
| `main` has a version that isn't tagged | At once. The owner merged the release pull request | `main` as it is |
| Something else that ships has changed | Once the last release is a week old, unless it [waits for the owner](#changes-to-the-hardware-code-wait) | All of `main` |

Ordinary changes wait for a week so that AUR users get one update with all of them instead of one per merge. Changes to CI, docs and dev-dependencies never cause a release. `UNSHIPPED` in [`release_config.sh`](.github/scripts/release_config.sh) lists those paths.

Every release goes through the same steps, one release at a time:

1. The release is one commit with the new version and its [CHANGELOG.md](CHANGELOG.md) section. What you write under Unreleased becomes the section.
2. That exact commit has to pass the tests, and the `arch-sense` package has to build, install on a clean Arch system and start there. If one of these fails, nothing is published and an issue asks for the owner. The next daily run tries again.
3. Then [`release.yml`](.github/workflows/release.yml) tags the commit, publishes the source tarball with a build attestation, and updates the `arch-sense` AUR package, which builds from that tarball.
4. [`bring_back.sh`](.github/scripts/bring_back.sh) merges the tag into `main`.

When a run dies between two of these steps, the next one picks up there.

The version follows the commits since the last release: a breaking change (`feat!:` or a `BREAKING CHANGE:` footer) makes it a major one, a `feat:` a minor one, anything else a patch.

### What the install check can't show

GitHub's runners have no Acer laptop. The check installs `arch-sense` next to the `linuwu-sense-dkms-git` that is on the AUR, and proves that the files land where they should, that the group and the state folder exist, that systemd and udev accept the unit and the rules, that the TUI draws and quits on the simulated laptop, that the Doctor runs, and that Boot Restore exits cleanly with nothing saved.

It can't show any of these:

- A fan, battery, Thermal Profile or keyboard control does what it says. The tests use fake hardware trees and a recording keyboard.
- The udev rules give the group its access on a real device.
- The kernel module loads, or works once loaded. It is only compiled.
- Boot Restore works at boot.
- The app behaves on a laptop where the hardware answers differently than the fake trees do.

### Changes to the hardware code wait

Because of that, a release that changes what controls the hardware, or what gives access to it, waits for the owner's yes. It keeps its number, patch or minor. An issue links the release pull request, and merging that is the yes.

`ask_first` in [`release_config.sh`](.github/scripts/release_config.sh) decides. Everything that ships counts, new files too: fans, battery, Thermal Profile, lighting, Boot Restore, the settings list with its mouse clicks, `Cargo.toml`, the udev rules, the systemd unit, the install script and the USB library. Only the files that just draw (`HARMLESS`), version numbers, other dependencies' updates, docs and tests don't. [`test_ask_first.sh`](.github/scripts/test_ask_first.sh) runs on every pull request. It fails when a file on the `HARMLESS` list can do more than draw, when something is compiled from a folder that doesn't count, and when a new dependency isn't sorted yet.

A security fix that only updates vulnerable crates never waits. Say in the pull request whether you tried a hardware change on a laptop.

### The release pull request

[`release-pr.yml`](.github/workflows/release-pr.yml) keeps a pull request open that shows the next ordinary release. Nobody has to merge it. Merging it releases that version the same day. If a security release or an undo takes that version number first, the pull request is opened again with the next one.

A major version goes out only that way, and so does a change to the hardware code. An issue assigned to the owner links the pull request, and merging it is the whole approval. Until then security fixes still go out, and everything else waits.

### Security fixes

Only RustSec vulnerabilities in crates the packages contain count, and `deny.toml` can ignore one with a reason. The release takes the last one, changes those crates in `Cargo.lock` to what `main` uses, and bumps the patch version. The commit also takes `main`'s workflow files, because GitHub won't let a workflow push older ones. When the fix needs more than `Cargo.lock`, all of `main` is released that day instead. Each crate that can be fixed is, whatever the others need, and the release notes name what stays open.

### When it stops

An issue named "A release needs you" says why and what to do, and closes once the last release is on GitHub and in the AUR. It opens when a release fails, after three automatic releases in a week, when `main`'s dependencies have a vulnerability the last release doesn't, or when someone changed the release pull request by hand.

```sh
gh workflow disable security-release.yml                     # stop every automatic release (enable turns it back on)
gh workflow run security-release.yml -f undo=v2.1.1          # ship that version again as the newest
gh workflow run security-release.yml -f now=true             # release main without waiting for the week to end
gh workflow run security-release.yml -f now=true -f dry_run=true   # build, test and install it, publish nothing
```

When an undo fails before it has published anything, an issue named "An undo needs you" says so. Nothing tries an undo again by itself and nothing closes that issue, so run the command again and close it.

An undo also pauses automatic releases, security fixes included, until the release pull request is merged after it. Revert or pin what was bad on `main` before that.

### By hand

Disable `security-release.yml` first, or it releases the new version as soon as `main` has it. Then bump `Cargo.toml`, run `cargo update -p arch-sense`, set `pkgver` in `packaging/aur/arch-sense/PKGBUILD`, turn the Unreleased section into `## [X.Y.Z] - <date>`, and commit `chore(release): vX.Y.Z`. When CI is green:

```sh
git tag -s vX.Y.Z -m "Arch-Sense vX.Y.Z"
git push origin vX.Y.Z
gh release create vX.Y.Z --verify-tag --title "Arch-Sense vX.Y.Z" --notes-file NOTES.md
```

Publishing the release, not the tag, starts `release.yml`. Nothing has to be recorded on `main` afterwards: the PKGBUILD there says `SKIP` for the tarball, and `release.yml` puts the checksum in what it pushes to the AUR.

### The kernel module package

`linuwu-sense-dkms-git` has no releases. Its PKGBUILD names one upstream commit, and everybody who builds it gets that one. [`aur-linuwu.yml`](.github/workflows/aur-linuwu.yml) runs daily and after every change to [its files](packaging/aur/linuwu-sense-dkms-git). It pins upstream's latest commit, builds the package, compiles the module for Arch's current kernel, and compares the files with the AUR's. It sets `pkgrel` by itself. When upstream or a new kernel breaks the build, the daily report opens an issue.

The module writes to the hardware, so when the files differ, the push waits until the owner approves it in the environment `hardware-release`. GitHub asks them, in its app too, and the run's page shows what changed in the module and in the packaging. Until then users keep the commit they have, and each daily run replaces the one that waits and asks again. Nothing waits while the files match.

To refuse, reject the run. Then revert the change on `main`, or for an upstream commit, put the last good one in `_commit` in the [PKGBUILD](packaging/aur/linuwu-sense-dkms-git/PKGBUILD) with ` # held` after it, or the next run asks again. Remove ` # held` to follow upstream again.

Users update it like any other AUR package. `pkgver` is the pinned commit's number and hash, so it rises with each new pin. Paru and yay don't look for newer commits of a pinned source, so `--devel` has nothing to do here.
