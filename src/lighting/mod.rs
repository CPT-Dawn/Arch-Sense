//! Keyboard lighting: one abstraction over every Lighting Backend.
//!
//! A [`LightingBackend`] declares what it can do: its Lighting Effects (each
//! saying which parameters it uses), its directions, how many zones it colours
//! and whether it can pick colours at random. A [`Lighting`] is one complete
//! configuration for a backend, and [`apply`] sends it to the hardware. The UI
//! only reads the declarations, so a new backend needs no UI changes.
//!
//! Saved Lighting, the persisted [`Lighting`], lives in [`saved`].

mod four_zone;
pub mod saved;
mod sunrex_usb;
mod usb_hid;

use std::fmt;
use std::path::Path;

use anyhow::{Result, anyhow};

use crate::keyboard::{
    KeyboardTransport, SUNREX_PRODUCT_ID, SUNREX_VENDOR_ID, UsbAccess, keyboard_access, sunrex_node,
};
use crate::machine::MachineRoot;

/// The mechanism that drives a keyboard's RGB.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum LightingBackend {
    /// The PH16-71-family Chicony keyboard (`04f2:0117`), spoken to directly over USB.
    UsbHid,
    /// Linuwu-Sense's `four_zoned_kb` attributes: effects, plus a colour per zone.
    FourZone,
    /// The PH16-72's Jing-Mold keyboard (`05af:666a`), spoken to through hidraw
    /// feature reports. Experimental: untested on a real keyboard.
    SunrexUsb,
}

impl LightingBackend {
    /// The name the header shows, e.g. "USB HID".
    pub fn name(self) -> &'static str {
        match self {
            Self::UsbHid => "USB HID",
            Self::FourZone => "Four-Zone",
            Self::SunrexUsb => "Sunrex USB",
        }
    }

    /// The Lighting Effects this backend offers, in the order the UI lists them.
    pub fn effects(self) -> &'static [Effect] {
        match self {
            Self::UsbHid => &usb_hid::EFFECTS,
            Self::FourZone => &four_zone::EFFECTS,
            Self::SunrexUsb => &sunrex_usb::EFFECTS,
        }
    }

    /// The effect called `name`, if this backend has it.
    pub fn effect(self, name: &str) -> Option<&'static Effect> {
        self.effects().iter().find(|effect| effect.name == name)
    }

    /// The directions a directional effect can travel in.
    pub fn directions(self) -> &'static [&'static str] {
        match self {
            Self::UsbHid => &usb_hid::DIRECTIONS,
            Self::FourZone => &four_zone::DIRECTIONS,
            Self::SunrexUsb => &sunrex_usb::DIRECTIONS,
        }
    }

    /// How many zones the backend colours separately (1 for a whole keyboard).
    pub fn zones(self) -> usize {
        match self {
            Self::UsbHid | Self::SunrexUsb => 1,
            Self::FourZone => four_zone::ZONES,
        }
    }

    /// Whether the keyboard itself can pick the colours ([`Colour::Random`]).
    pub fn has_random_colour(self) -> bool {
        match self {
            Self::UsbHid => true,
            Self::FourZone | Self::SunrexUsb => false,
        }
    }

    /// Where to report how an experimental backend behaves on real hardware;
    /// `None` for a backend that is known to work.
    pub fn experimental(self) -> Option<&'static str> {
        match self {
            Self::SunrexUsb => Some(SUNREX_REPORT_URL),
            Self::UsbHid | Self::FourZone => None,
        }
    }

    /// The lighting a keyboard gets before anything is saved: static white at 30%.
    pub fn default_lighting(self) -> Lighting {
        Lighting {
            backend: self,
            effect: self.effect("Static").unwrap_or_else(|| &self.effects()[0]),
            colours: vec![Colour::Rgb(Rgb::WHITE); self.zones()],
            brightness: 30,
            speed: 50,
            direction: self.directions()[0],
        }
    }
}

/// A Lighting Effect: an animation or static pattern the keyboard renders itself.
#[derive(Debug, PartialEq, Eq)]
pub struct Effect {
    pub name: &'static str,
    /// The backend's own number for the effect (a USB HID opcode, a Four-Zone
    /// mode, a Sunrex USB effect code).
    pub code: u8,
    /// The parameters the effect uses; the UI hides the rest.
    pub uses: Uses,
}

/// Which parameters of a [`Lighting`] an [`Effect`] pays attention to.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Uses {
    pub colour: bool,
    pub brightness: bool,
    pub speed: bool,
    pub direction: bool,
    /// Whether each zone can take its own colour (the UI then offers a Zone selector).
    pub zones: bool,
}

/// A 24-bit RGB colour.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Rgb {
    pub r: u8,
    pub g: u8,
    pub b: u8,
}

impl Rgb {
    pub const WHITE: Self = Self::new(255, 255, 255);

    pub const fn new(r: u8, g: u8, b: u8) -> Self {
        Self { r, g, b }
    }

    /// Parses exactly six hex digits, e.g. `ff8800` (no `#`).
    pub fn from_hex(hex: &str) -> Option<Self> {
        if hex.len() != 6 || !hex.chars().all(|c| c.is_ascii_hexdigit()) {
            return None;
        }
        let value = u32::from_str_radix(hex, 16).ok()?;
        Some(Self::new(
            (value >> 16) as u8,
            (value >> 8) as u8,
            value as u8,
        ))
    }
}

impl fmt::Display for Rgb {
    /// `#RRGGBB`.
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "#{:02X}{:02X}{:02X}", self.r, self.g, self.b)
    }
}

/// The curated palette the Colour row offers, in swatch order.
pub const PALETTE: [(&str, Rgb); 10] = [
    ("Red", Rgb::new(255, 70, 70)),
    ("Orange", Rgb::new(255, 142, 45)),
    ("Gold", Rgb::new(250, 204, 21)),
    ("Emerald", Rgb::new(52, 211, 153)),
    ("Cyan", Rgb::new(34, 211, 238)),
    ("Blue", Rgb::new(96, 165, 250)),
    ("Violet", Rgb::new(167, 139, 250)),
    ("Magenta", Rgb::new(232, 121, 249)),
    ("Pink", Rgb::new(244, 114, 182)),
    ("White", Rgb::WHITE),
];

/// One zone's colour.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Colour {
    Rgb(Rgb),
    /// The keyboard picks; only on backends that can ([`LightingBackend::has_random_colour`]).
    Random,
}

impl Colour {
    /// The palette name, "Random", or `#RRGGBB` for a custom colour.
    pub fn name(self) -> String {
        match self {
            Self::Random => "Random".to_string(),
            Self::Rgb(rgb) => PALETTE
                .iter()
                .find(|(_, colour)| *colour == rgb)
                .map_or_else(|| rgb.to_string(), |(name, _)| name.to_string()),
        }
    }
}

/// One complete lighting configuration for a backend.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Lighting {
    pub backend: LightingBackend,
    /// One of `backend.effects()`.
    pub effect: &'static Effect,
    /// One colour per zone, `backend.zones()` of them.
    pub colours: Vec<Colour>,
    /// Percent, 0..=100.
    pub brightness: u8,
    /// Percent, 0..=100; 100 is fastest.
    pub speed: u8,
    /// One of `backend.directions()`.
    pub direction: &'static str,
}

impl Lighting {
    /// The first zone's colour: the whole keyboard's on a single-zone backend.
    pub fn colour(&self) -> Colour {
        self.colours
            .first()
            .copied()
            .unwrap_or(Colour::Rgb(Rgb::WHITE))
    }
}

/// Where owners of the PH16-72 report how the experimental Sunrex USB backend behaves.
pub const SUNREX_REPORT_URL: &str = "https://github.com/CPT-Dawn/Arch-Sense/issues/3";

/// Where to learn how to help support a keyboard Arch-Sense can't drive yet.
pub const CONTRIBUTING_URL: &str = "https://github.com/CPT-Dawn/Arch-Sense#contributing";

/// A USB keyboard that exists on Linuwu-Sense laptops but that no Lighting Backend drives yet.
#[derive(Debug, PartialEq, Eq)]
pub struct UnsupportedKeyboard {
    pub vendor: u16,
    pub product: u16,
    pub name: &'static str,
}

impl fmt::Display for UnsupportedKeyboard {
    /// E.g. `Jing-Mold per-key 05af:766a`.
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} {:04x}:{:04x}", self.name, self.vendor, self.product)
    }
}

/// The PH16-72 keyboard's per-key siblings: Acer's driver lights them with a
/// frame of colours per key, not the Sunrex USB effect reports.
const UNSUPPORTED_KEYBOARDS: [UnsupportedKeyboard; 5] = [
    per_key(0x766a),
    per_key(0x766b),
    per_key(0x766c),
    per_key(0x766d),
    per_key(0x766e),
];

const fn per_key(product: u16) -> UnsupportedKeyboard {
    UnsupportedKeyboard {
        vendor: 0x05af,
        product,
        name: "Jing-Mold per-key",
    }
}

/// What [`detect`] found.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Detection {
    /// A keyboard Arch-Sense can drive.
    Backend(LightingBackend),
    /// A keyboard we recognise but can't drive yet.
    Unsupported(&'static UnsupportedKeyboard),
    /// No RGB keyboard found.
    None,
}

impl Detection {
    /// The backend, if one was found.
    pub fn backend(self) -> Option<LightingBackend> {
        match self {
            Self::Backend(backend) => Some(backend),
            Self::Unsupported(_) | Self::None => None,
        }
    }
}

/// Finds the keyboard's Lighting Backend on `machine`: Four-Zone when
/// Linuwu-Sense exposes it, otherwise USB HID or Sunrex USB when that keyboard
/// is plugged in, otherwise a known unsupported keyboard, otherwise nothing.
pub fn detect(machine: &MachineRoot) -> Detection {
    let usb = usb_ids(machine);
    if machine.four_zone_kb_dir().is_dir() {
        Detection::Backend(LightingBackend::FourZone)
    } else if keyboard_access(machine) != UsbAccess::NotFound {
        Detection::Backend(LightingBackend::UsbHid)
    } else if usb.contains(&(SUNREX_VENDOR_ID, SUNREX_PRODUCT_ID)) {
        Detection::Backend(LightingBackend::SunrexUsb)
    } else {
        UNSUPPORTED_KEYBOARDS
            .iter()
            .find(|keyboard| usb.contains(&(keyboard.vendor, keyboard.product)))
            .map_or(Detection::None, Detection::Unsupported)
    }
}

/// The `(vendor, product)` of every USB device plugged into `machine`.
fn usb_ids(machine: &MachineRoot) -> Vec<(u16, u16)> {
    let id = |device: &Path, attr: &str| {
        let text = std::fs::read_to_string(device.join(attr)).ok()?;
        u16::from_str_radix(text.trim(), 16).ok()
    };
    let Ok(entries) = std::fs::read_dir(machine.usb_devices_dir()) else {
        return Vec::new();
    };
    entries
        .flatten()
        .filter_map(|entry| {
            let device = entry.path();
            Some((id(&device, "idVendor")?, id(&device, "idProduct")?))
        })
        .collect()
}

/// Sends `lighting` to its backend's hardware: USB HID packets and Sunrex USB
/// feature reports go through `keyboard`, Linuwu-Sense attributes resolve
/// under `machine`.
pub fn apply(
    lighting: &Lighting,
    machine: &MachineRoot,
    keyboard: &mut dyn KeyboardTransport,
) -> Result<()> {
    match lighting.backend {
        LightingBackend::UsbHid => keyboard.send(&usb_hid::packets(lighting)),
        LightingBackend::FourZone => four_zone::write(lighting, machine),
        LightingBackend::SunrexUsb => {
            let node = sunrex_node(machine).ok_or_else(|| {
                anyhow!(
                    "no hidraw node of the Sunrex USB keyboard (05af:666a) has its lighting interface (Usage Page 0xFF02)"
                )
            })?;
            keyboard.set_features(&node, &sunrex_usb::reports(lighting))
        }
    }
}
