//! The Sunrex USB Lighting Backend (Jing-Mold `05af:666a`, Predator PH16-72).
//! Experimental: nobody has confirmed it on a real keyboard yet (issue #3).
//!
//! The protocol comes from cleyton1986/predator-sense
//! (`predator-sense-gui/src/hardware/magic_rgb.rs`), which decompiled Acer's
//! `SunrexUSBKeyboard.dll` from two PredatorSense releases. This is our own
//! implementation of those facts, not a copy of that GPL-3.0 code.
//!
//! Every command is four 9-byte HID feature reports to the keyboard's vendor
//! hidraw node (report ID 0 first), sent about 15 ms apart:
//!
//! ```text
//! hello    00 B1 00 00 00 00 00 00 4E
//! select   00 08 02 00 00 00 00 00 F5
//! effect   00 08 02 code speed bright dir wave chk    chk = !(speed+dir+wave+bright+code+0A)
//! colour   00 14 00 mag  R     G      B   00   chk    chk = !(mag+R+G+B+14)
//! ```
//!
//! `speed` is 10 - (0..=9, higher is faster), `bright` is 0..=100 percent,
//! `dir` is E0 when reversed, `wave` is 1 (2 reversed) for Wave and 0 for
//! every other effect, and `mag` is 1 for the effect codes 40..=4E. Sums wrap
//! at 8 bits. The keyboard takes one colour for all its keys.

use super::{Colour, Effect, Lighting, Rgb, Uses};
use crate::keyboard::FeatureReport;

const HELLO: FeatureReport = [0x00, 0xB1, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x4E];
const SELECT: FeatureReport = [0x00, 0x08, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF5];
const SPEED_MAX: u16 = 9;
const REVERSED: u8 = 0xE0;
const WAVE: u8 = 0x43;

/// The keyboard only knows "as designed" and "reversed"; which way is which on
/// the keys is not known yet.
pub(super) const DIRECTIONS: [&str; 2] = ["Normal", "Reversed"];

const fn effect(
    name: &'static str,
    code: u8,
    colour: bool,
    speed: bool,
    direction: bool,
) -> Effect {
    Effect {
        name,
        code,
        uses: Uses {
            colour,
            brightness: true,
            speed,
            direction,
            zones: false,
        },
    }
}

/// The effects of the older driver builds; 4B..=4E (Slash variants), 50 (row
/// wave) and 51 (swiping) appear only in newer ones and are left out.
pub(super) const EFFECTS: [Effect; 11] = [
    Effect {
        name: "Off",
        code: 0x40,
        uses: Uses {
            colour: false,
            brightness: false,
            speed: false,
            direction: false,
            zones: false,
        },
    },
    effect("Static", 0x41, true, false, false),
    effect("Breathing", 0x42, true, true, false),
    effect("Wave", WAVE, false, true, true),
    effect("Snake", 0x44, true, true, true),
    effect("Neon", 0x45, false, true, false),
    effect("Spot", 0x46, true, true, false),
    effect("Stars", 0x47, true, true, false),
    effect("Rainbow", 0x48, false, true, false),
    effect("Slash", 0x49, true, true, true),
    effect("Zoom", 0x4A, true, true, false),
];

/// The feature reports that put `lighting` on the keyboard, in order.
pub(super) fn reports(lighting: &Lighting) -> Vec<FeatureReport> {
    let effect = lighting.effect;
    let uses = effect.uses;
    let speed = if uses.speed {
        ((lighting.speed.min(100) as u16 * SPEED_MAX + 50) / 100) as u8
    } else {
        0
    };
    let speed = 10 - speed.min(9);
    let brightness = if uses.brightness {
        lighting.brightness.min(100)
    } else {
        0
    };
    let reversed = uses.direction && lighting.direction == DIRECTIONS[1];
    let direction = if reversed { REVERSED } else { 0x00 };
    let wave = if effect.code == WAVE {
        u8::from(reversed) + 1
    } else {
        0
    };
    // Effects that pick their own colours get black, as does Off.
    let rgb = match lighting.colour() {
        Colour::Rgb(rgb) if uses.colour => rgb,
        _ => Rgb::new(0, 0, 0),
    };
    let magic = u8::from((0x40..=0x4E).contains(&effect.code));

    let effect_report = [
        0x00,
        0x08,
        0x02,
        effect.code,
        speed,
        brightness,
        direction,
        wave,
    ];
    let colour_report = [0x00, 0x14, 0x00, magic, rgb.r, rgb.g, rgb.b, 0x00];
    vec![
        HELLO,
        SELECT,
        with_checksum(
            effect_report,
            &[speed, direction, wave, brightness, effect.code, 0x0A],
        ),
        with_checksum(colour_report, &[magic, rgb.r, rgb.g, rgb.b, 0x14]),
    ]
}

/// `report` with its last byte: the bitwise NOT of the wrapping sum of `summed`.
fn with_checksum(report: [u8; 8], summed: &[u8]) -> FeatureReport {
    let sum = summed.iter().fold(0u8, |sum, &byte| sum.wrapping_add(byte));
    let mut full = [0; 9];
    full[..8].copy_from_slice(&report);
    full[8] = !sum;
    full
}
