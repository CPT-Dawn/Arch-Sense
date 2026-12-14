## Agent skills

### Issue tracker

Issues are tracked in GitHub Issues on CPT-Dawn/Arch-Sense (via `gh`). See `docs/agents/issue-tracker.md`.

### Triage labels

Default vocabulary: needs-triage, needs-info, ready-for-agent, ready-for-human, wontfix. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.

## Commands

- Build: `cargo build --release`
- Test: `cargo test --all-targets` (CI runs `cargo test --locked`)
- Lint: `cargo clippy --all-targets -- -D warnings` and `cargo fmt --check`
- Packaging checks (both AUR packages): `packaging/check.sh` (add `--build` for makepkg)
- Run safely: `cargo run --release -- --demo` (simulated laptop) and `target/release/arch-sense doctor` (read-only). Never run the plain TUI or `--apply` in automation: they write to real hardware.
- Release: bump `version` in Cargo.toml, `cargo update -p arch-sense`, and `pkgver` in `packaging/aur/arch-sense/PKGBUILD`; add the release to `CHANGELOG.md`; commit `chore(release): …`; `git tag -s vX.Y.Z -m "Arch-Sense vX.Y.Z"`; push main and the tag; publish with `gh release create vX.Y.Z --notes-file …`. Publishing triggers `.github/workflows/release.yml`, which pushes the AUR package. Then record the checksum on main by hand: copy the `sha256sums` line from `curl -s 'https://aur.archlinux.org/cgit/aur.git/plain/PKGBUILD?h=arch-sense'` into `packaging/aur/arch-sense/PKGBUILD`, check its first entry against `curl -sL https://github.com/CPT-Dawn/Arch-Sense/archive/refs/tags/vX.Y.Z.tar.gz | sha256sum`, and commit `chore(aur): bump arch-sense PKGBUILD to X.Y.Z`.

<!-- factory:begin: factory init writes this section; edit outside it -->
## Factory

- Gate: `cargo fmt --check && cargo clippy --all-targets --locked -- -D warnings && cargo test --locked`
- Verify: `cargo fmt --check && cargo clippy --all-targets --locked -- -D warnings && cargo test --locked && packaging/check.sh`
- Work is done when the gate passes. The verify is the full run: once, after review, before the push.
- Hooks: the factory's hooks watch every tool call. A command they refuse says why: do what it says, never work around it.
- Lab: this repo declares no stacks or devices, so it takes no devlab lease.
<!-- factory:end -->
