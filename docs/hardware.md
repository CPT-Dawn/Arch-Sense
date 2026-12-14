# Supported hardware

Which laptops and keyboards Arch-Sense drives. Detection lives in [`src/capabilities.rs`](../src/capabilities.rs) and the keyboard backends in [`src/lighting/`](../src/lighting).

## Does my laptop work?

**If [Linuwu-Sense](https://github.com/0x7375646F/Linuwu-Sense) supports your laptop, Arch-Sense does too.** Arch-Sense is a frontend for that kernel module, so check its README for your model first.

Arch-Sense detects your laptop's Sense Interface (Predator Sense or Nitro Sense) and shows only the Capabilities it actually has:

| Section | Controls |
| --- | --- |
| Watch | CPU and GPU temperatures, fan speeds, battery level and power draw, live |
| Performance | Thermal Profile (for example Quiet, Balanced, Performance), fans on Auto or Max |
| Battery | 80% charge limit, USB charging while off, battery calibration |
| System | Boot animation, LCD overdrive, keyboard backlight timeout |
| Lighting | Effects, colours (palette, custom hex or per zone), brightness, speed, direction |

## Keyboards

Everything except keyboard lighting works the same on every supported laptop. Lighting depends on the keyboard:

| Keyboard | Works? | What you get |
| --- | --- | --- |
| **Four-zone RGB** (many Nitro and older Predator models) | ✅ Yes | Static colours (all zones or one at a time), Breathing, Neon, Wave, Shifting, Zoom, Meteor, Twinkling |
| **Chicony `04f2:0117`** (Predator PH16-71 family) | ✅ Yes | Static, Breathing, Wave, Snake, Ripple, Rainbow, Rain, Lightning, Spot, Stars, Fireball, Snow, Heartbeat |
| **Jing-Mold `05af:666a`** (Predator PH16-72) | Experimental | Off, Static, Breathing, Wave, Snake, Neon, Spot, Stars, Rainbow, Slash, Zoom, in one colour. Untested on a real keyboard, see [Sunrex USB](#sunrex-usb-experimental) |
| **Jing-Mold `05af:766a` to `766e`** (per-key RGB) | ❌ Not yet | The app says so. You can [help add it](../CONTRIBUTING.md#support-a-new-keyboard) |
| **ENE KB5130** (some 2025+ models) | ⚠️ No | The keyboard accepts commands and ignores them, a [known upstream limitation](https://github.com/0x7375646F/Linuwu-Sense#note-for-2025-models-enek5130-keyboards); the Doctor warns you |

Not sure which keyboard you have? Run `arch-sense doctor`: the *Lighting Backend* line tells you.

## Sunrex USB (experimental)

The PH16-72's Jing-Mold keyboard (`05af:666a`) runs on the **Sunrex USB** Lighting Backend. Nobody has run it on a real keyboard yet. If you own one, try a few effects and say what happened on [issue #3](https://github.com/CPT-Dawn/Arch-Sense/issues/3), working or not. The app and the Doctor both ask for that report.

The protocol comes from [cleyton1986/predator-sense](https://github.com/cleyton1986/predator-sense) (`predator-sense-gui/src/hardware/magic_rgb.rs`, GPL-3.0), which decompiled Acer's `SunrexUSBKeyboard.dll` from two PredatorSense releases. Arch-Sense implements those facts in its own code ([`src/lighting/sunrex_usb.rs`](../src/lighting/sunrex_usb.rs)) and copies none of that project's code.

- **Which node.** Of the keyboard's hidraw nodes (`HID_ID=0003:000005AF:0000666A` in `/sys/class/hidraw/hidrawN/device/uevent`), Arch-Sense uses the one whose report descriptor's first Usage Page is the vendor page `0xFF02` (bytes `06 02 FF`).
- **What it sends.** Each change is four 9-byte HID feature reports (`HIDIOCSFEATURE`, report ID 0 first), about 15 ms apart: `00 B1 00 00 00 00 00 00 4E`, then `00 08 02 00 00 00 00 00 F5`, then the effect report, then the colour report. The keyboard takes one colour for all its keys.
- **Permissions.** The package's udev rule gives the `arch-sense` group write access to the keyboard's hidraw nodes, but not read access (mode `0620`), because one of those nodes carries keystrokes.
- **Known risk.** The sibling per-key keyboards (`05af:766a` to `766e`) ignore this effect sequence and need a frame of per-key colours instead. If the 666a turns out to behave the same, the reports go through without error and the lights don't change.

## GPU temperature

Arch-Sense reads temperatures from hwmon first. When hwmon has no GPU sensor, it falls back to `nvidia-smi` from the optional `nvidia-utils` package.

[Back to the README](../README.md)
