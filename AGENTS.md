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
- Release: nothing to do. `security-release.yml` releases security fixes the same day and everything else weekly, and merging the release PR (`release-pr.yml` keeps it current) releases that day. A major version, and any release that changes what reaches the hardware (`ask_first` in `release_config.sh`), waits for the owner to merge that PR: never merge it for them. Never bump the version on `main` yourself: an untagged version there is released at once. CONTRIBUTING.md, Releases, has the undo, the dry run, the way to release by hand, and what the install check can't show.
- Release scripts: `.github/scripts/test_release_scripts.sh` and `test_release_config.sh` test them, and `test_ask_first.sh` tests what waits for the owner. A new file counts as hardware code until it is in `HARMLESS`, and a new dependency has to go into `HARDWARE_CRATES` or `OTHER_DEPENDENCIES`. `release_lib.sh`, `release_pr.sh`, `security_release.sh`, `release_issues.sh`, `bring_back.sh`, `check_branch.sh` and `test_release_scripts.sh` are identical in every CPT-Dawn app repo: put what is particular to this one in `release_config.sh`, and change a shared script in all of them.
- AUR: `packaging/aur/arch-sense/PKGBUILD` keeps `SKIP` as the tarball's checksum, and `release.yml` fills it in on the way to the AUR. `aur-linuwu.yml` pushes `packaging/aur/linuwu-sense-dkms-git`, with upstream's latest commit pinned in it, when that differs from the AUR and the owner has approved the run in the environment `hardware-release`: never approve it for them. `_commit` in the repository is only a starting value, unless it ends in `# held`.

<!-- gantry:begin: gantry init writes this section; edit outside it -->
## Gantry

- Agent-first: agents write, review, land and maintain the code here. The owner decides what the product does and does not read the code, so what no check proves, nobody has checked. A rule that matters is a check whose failure says the fix, and prose holds only what a check can't.
- The next agent starts cold and copies the code it finds. Keep one way to do each thing: a change moves every caller, deletes the path it replaces, and corrects the docs and comments that describe it. Keep an old path only for released builds, saved data or outside users that need it, and say which.
- Tests: take the expected value from the spec, never from what the code returns, and see each new test fail without its change. Loosening, skipping or deleting a check to get to green needs a reason from the spec, in the commit.
- Gate: `cargo fmt --check && cargo clippy --all-targets --locked -- -D warnings && cargo test --locked`
- Verify: `cargo fmt --check && cargo clippy --all-targets --locked -- -D warnings && cargo test --locked && packaging/check.sh`
- Work is done when the gate passes. The verify is the full run: once, after review, before the push.
- Hooks: Gantry's hooks watch every tool call. A command they refuse says why: do what it says, never work around it.
- Lab: this repo declares no stacks or devices, so it takes no devlab lease.
<!-- gantry:end -->
