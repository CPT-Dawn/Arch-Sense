# Changelog

What changed in each release. The full notes for every version are on [GitHub Releases](https://github.com/CPT-Dawn/Arch-Sense/releases).

## [2.1.3] - 2027-01-02

A maintenance release; no config, CLI or file-location changes.

- **Dependencies:** updated anyhow 1.0.106, serde_json 1.0.158, signal-hook 0.4.7.

## [2.1.2] - 2026-12-31

Static colours on four-zone keyboards now always reach every zone; no config, CLI or file-location changes.

- **Four-Zone lighting:** when all four zones had the same static colour, some keyboards (reported on the Nitro AN515-45) kept the old colour of the last zone you changed. Arch-Sense now sets each zone's colour every time, also when you pick one colour for all zones. Thanks to Reynardd for the report and for finding the line (#43).

## [2.1.1] - 2026-12-14

A test fix so the AUR package builds again; the app itself is unchanged.

- **Build:** the test that checks a hung `nvidia-smi` gets cleaned up looked for any process named `sleep 30` on the whole machine. When another program was sleeping for 30 seconds, `makepkg`'s check step failed and the package didn't install. The test now checks the exact process it started.

## [2.1.0] - 2026-12-14

An experimental Lighting Backend for the Predator PH16-72's keyboard; no config, CLI or file-location changes.

- **Sunrex USB (experimental):** the Jing-Mold `05af:666a` keyboard is no longer "not supported". Arch-Sense drives it through its hidraw node with Off, Static, Breathing, Wave, Snake, Neon, Spot, Stars, Rainbow, Slash and Zoom, in one colour, with brightness, speed and a reversed direction. The protocol comes from a decompiled Acer driver and nobody has confirmed it on a real keyboard yet. The header, the Lighting section and the Doctor all say so and ask for a report on #3.
- **Permissions:** the udev rule lets the `arch-sense` group write the keyboard's hidraw nodes but not read them, so group members can't read keystrokes. The package re-triggers hidraw on install, so no reboot is needed.
- **Unsupported keyboards:** the Jing-Mold per-key keyboards (`05af:766a` to `766e`) now get the "not supported yet" panel.

## [2.0.3] - 2026-11-18

One Doctor fix; no config, CLI or file-location changes.

- **Doctor:** with `linuwu-sense-dkms-git` installed but no `linux-headers`, pacman's DKMS hook skips the build silently and DKMS never registers the module. The Doctor used to call Linuwu-Sense "not installed" and suggest reinstalling it; it now finds the source in `/usr/src`, says the kernel headers are missing and points to `sudo pacman -S linux-headers` (or `sudo dkms autoinstall` if the headers are there) (#37).

## [2.0.2] - 2026-11-09

Bug fixes; no config, CLI or file-location changes.

- **Sensors:** the CPU card shows the Package temperature, not a random core; AMD GPUs show `edge`, not VRAM (#23). Ryzen laptops with an NVIDIA card show the dGPU (#24). A lone GPU fan is no longer shown as the CPU fan (#25). A hung `nvidia-smi` can no longer freeze the app (#32).
- **Dashboard:** battery calibration needs a real `y` (#27). Lighting errors say why (#26). `NO_COLOR` keeps the Fans gauge readable (#28). The Battery card keeps its watt unit at 80 columns (#30). "# custom" stays visible and clickable at 110–115 columns (#35).
- **Terminal:** SIGTERM, SIGINT and SIGHUP quit cleanly and restore the terminal; `--demo` cleans up its temp folder (#31).
- **Doctor:** Permissions checks the controls are writable (#33). Scrolling back up works after overscrolling (#34). An Acer with no DMI model name is no longer called unsupported (#29).

## [2.0.1] - 2026-10-28

- `arch-sense --demo`: the Doctor examines the simulated laptop, not your machine.
- The README gained a demo GIF, a quick start and troubleshooting entries.

## [2.0.0] - 2026-10-28

A rewrite around one idea: if Linuwu-Sense supports your laptop, Arch-Sense does too.

- **Every Linuwu-Sense laptop:** detects the Sense Interface and shows only the Capabilities that work.
- **Two Lighting Backends:** Four-Zone keyboards via Linuwu-Sense, and the Chicony `04f2:0117` USB keyboard (PH16-71 family) driven directly.
- **New dashboard:** sensor cards on top, one settings list below, live apply, mouse support, help overlay, 16-colour and `NO_COLOR` fallback.
- **`arch-sense doctor`** and **`arch-sense --demo`**.
- **Packaged properly:** a sysusers group and udev rules for permissions, and `linuwu-sense-dkms-git` for the kernel module.

**Breaking:** permissions need the `arch-sense` group (pkexec is gone); Boot Restore is opt-in; fans are Auto or Max; there is no Enter-to-apply step; the kernel module comes from the AUR. See [Upgrading from v1](docs/installation.md#upgrading-from-v1).

## 1.x

- **1.3.0–1.3.2 (2026-04-28):** TUI update and better permission handling.
- **1.2.0 (2026-03-21):** RGB settings persist automatically when applied.
- **1.1.0 (2026-03-17):** library-first refactor; binary at `/usr/bin/arch-sense`, state in `/var/lib/arch-sense`.
- **1.0.0 (2026-02-23):** first release.
