//! The USB keyboards: finding them, and the transport that talks to them.
//!
//! All keyboard I/O goes through [`KeyboardTransport`], which sends either USB
//! HID packets (the Chicony `04f2:0117`) or hidraw feature reports (the Sunrex
//! `05af:666a`). [`HardwareTransport`] talks to the real keyboards;
//! [`RecordingTransport`] remembers what it was sent so tests and demo mode can
//! run without the hardware.
//!
//! Finding a keyboard and checking access is a read of the machine root
//! (sysfs plus the usbfs or hidraw device node), so it is fakeable too.

use std::fs::{self, File, OpenOptions};
use std::io::{self, ErrorKind};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread;
use std::time::Duration;

use anyhow::{Context, Result, anyhow, bail};
use rusb::{DeviceHandle, Error as UsbError, GlobalContext};

use crate::constants::setup_hint;
use crate::machine::MachineRoot;

/// One HID feature report the keyboard controller understands.
pub type Packet = [u8; 8];

/// One HID feature report for a hidraw node: the report ID (0), then 8 bytes.
pub type FeatureReport = [u8; 9];

/// USB vendor and product ID of the PH16-71-family keyboard controller.
pub const USB_HID_VENDOR_ID: u16 = 0x04F2;
pub const USB_HID_PRODUCT_ID: u16 = 0x0117;
const INTERFACE: u8 = 3;
const ENDPOINT: u8 = 0x04;
const TIMEOUT: Duration = Duration::from_millis(1000);

/// USB vendor and product ID of the PH16-72's Jing-Mold (Sunrex) keyboard.
pub const SUNREX_VENDOR_ID: u16 = 0x05AF;
pub const SUNREX_PRODUCT_ID: u16 = 0x666A;
/// The vendor-defined Usage Page of the Sunrex keyboard's lighting interface.
const SUNREX_USAGE_PAGE: u32 = 0xFF02;
/// Acer's driver leaves this long between two feature reports.
const SUNREX_REPORT_GAP: Duration = Duration::from_millis(15);

/// Sends lighting to the keyboard.
pub trait KeyboardTransport: Send {
    /// Sends USB HID `packets` in order, as one transaction.
    fn send(&mut self, packets: &[Packet]) -> Result<()>;

    /// Sets `reports` as HID feature reports on the hidraw device `node`, in
    /// order, as one transaction.
    fn set_features(&mut self, node: &Path, reports: &[FeatureReport]) -> Result<()>;
}

/// Feature-report transactions, each with the hidraw node it went to.
pub type FeatureLog = Vec<(PathBuf, Vec<FeatureReport>)>;

/// Remembers every transaction instead of touching USB. Clones share one log.
#[derive(Clone, Debug, Default)]
pub struct RecordingTransport {
    sent: Arc<Mutex<Vec<Vec<Packet>>>>,
    features: Arc<Mutex<FeatureLog>>,
}

impl RecordingTransport {
    /// Every transaction sent so far, oldest first.
    pub fn sent(&self) -> Vec<Vec<Packet>> {
        self.sent
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// Every feature-report transaction so far, oldest first, with its hidraw node.
    pub fn features(&self) -> FeatureLog {
        self.features
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }
}

impl KeyboardTransport for RecordingTransport {
    fn send(&mut self, packets: &[Packet]) -> Result<()> {
        self.sent
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(packets.to_vec());
        Ok(())
    }

    fn set_features(&mut self, node: &Path, reports: &[FeatureReport]) -> Result<()> {
        self.features
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push((node.to_path_buf(), reports.to_vec()));
        Ok(())
    }
}

/// The real keyboards: libusb for USB HID, hidraw ioctls for Sunrex USB.
#[derive(Clone, Copy, Debug, Default)]
pub struct HardwareTransport;

impl KeyboardTransport for HardwareTransport {
    fn send(&mut self, packets: &[Packet]) -> Result<()> {
        let handle = open_keyboard()?;
        let was_attached = handle.kernel_driver_active(INTERFACE).unwrap_or(false);

        if was_attached {
            handle.detach_kernel_driver(INTERFACE).with_context(|| {
                format!(
                    "failed to detach keyboard kernel driver on interface {INTERFACE}; {}",
                    setup_hint()
                )
            })?;
        }

        if let Err(error) = handle.claim_interface(INTERFACE).with_context(|| {
            format!(
                "failed to claim USB interface {INTERFACE}; {}",
                setup_hint()
            )
        }) {
            if was_attached {
                let _ = handle.attach_kernel_driver(INTERFACE);
            }
            return Err(error);
        }

        let _ = handle.clear_halt(ENDPOINT);

        let transfer = (|| -> Result<()> {
            for packet in packets {
                handle
                    .write_control(0x21, 0x09, 0x0300, INTERFACE as u16, packet, TIMEOUT)
                    .with_context(|| {
                        format!("USB control transfer failed for packet {packet:02X?}")
                    })?;
            }
            Ok(())
        })();

        let release = handle
            .release_interface(INTERFACE)
            .context("failed to release USB keyboard interface");

        if was_attached {
            let _ = handle.attach_kernel_driver(INTERFACE);
        }

        transfer?;
        release?;
        Ok(())
    }

    fn set_features(&mut self, node: &Path, reports: &[FeatureReport]) -> Result<()> {
        // Write-only: the udev rule grants the group no read, so no keystrokes leak.
        let file = OpenOptions::new().write(true).open(node).map_err(|error| {
            let hint = if error.kind() == ErrorKind::PermissionDenied {
                format!("; {}", setup_hint())
            } else {
                String::new()
            };
            anyhow!("opening {} failed: {error}{hint}", node.display())
        })?;
        for (index, report) in reports.iter().enumerate() {
            if index > 0 {
                thread::sleep(SUNREX_REPORT_GAP);
            }
            set_feature(&file, report).with_context(|| {
                format!("sending feature report {report:02X?} to {}", node.display())
            })?;
        }
        Ok(())
    }
}

/// `HIDIOCSFEATURE(len)` from `<linux/hidraw.h>`: `_IOC(_IOC_WRITE|_IOC_READ, 'H', 0x06, len)`.
const fn hidiocsfeature(len: usize) -> std::ffi::c_ulong {
    (3 << 30) | ((len as std::ffi::c_ulong) << 16) | ((b'H' as std::ffi::c_ulong) << 8) | 0x06
}

/// Sets one feature report on an open hidraw node.
fn set_feature(file: &File, report: &FeatureReport) -> io::Result<()> {
    use std::ffi::{c_int, c_ulong};
    use std::os::fd::AsRawFd;
    unsafe extern "C" {
        fn ioctl(fd: c_int, request: c_ulong, ...) -> c_int;
    }
    let mut buffer = *report;
    // SAFETY: `file` is open for the whole call, and `buffer` is exactly the
    // length the request encodes, so the kernel reads and writes only inside it.
    let result = unsafe {
        ioctl(
            file.as_raw_fd(),
            hidiocsfeature(buffer.len()),
            buffer.as_mut_ptr(),
        )
    };
    if result < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

fn open_keyboard() -> Result<DeviceHandle<GlobalContext>> {
    let devices = rusb::devices().context("listing USB devices")?;
    let mut found = false;
    let mut access_denied = false;
    let mut last_error = None;

    for device in devices.iter() {
        let desc = match device.device_descriptor() {
            Ok(desc) => desc,
            Err(err) => {
                last_error = Some(err.to_string());
                continue;
            }
        };

        if desc.vendor_id() != USB_HID_VENDOR_ID || desc.product_id() != USB_HID_PRODUCT_ID {
            continue;
        }

        found = true;
        match device.open() {
            Ok(handle) => return Ok(handle),
            Err(UsbError::Access) => access_denied = true,
            Err(err) => last_error = Some(err.to_string()),
        }
    }

    if access_denied {
        bail!(
            "Keyboard USB access denied (VID:04F2 PID:0117); {}",
            setup_hint()
        )
    } else if found {
        bail!(
            "Keyboard found but could not be opened: {}",
            last_error.unwrap_or_else(|| "unknown USB error".to_string())
        )
    } else {
        bail!("Keyboard not found (VID:04F2 PID:0117)")
    }
}

/// Whether the USB HID keyboard is plugged in and openable by this user.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum UsbAccess {
    Accessible,
    PermissionDenied,
    NotFound,
    Error(String),
}

/// Looks for the USB HID keyboard under the machine root and checks we may open it.
pub fn keyboard_access(machine: &MachineRoot) -> UsbAccess {
    let devices_dir = machine.usb_devices_dir();
    let entries = match fs::read_dir(&devices_dir) {
        Ok(entries) => entries,
        Err(error) if error.kind() == ErrorKind::NotFound => return UsbAccess::NotFound,
        Err(error) => {
            return UsbAccess::Error(format!("reading {}: {error}", devices_dir.display()));
        }
    };

    let mut result = UsbAccess::NotFound;
    for entry in entries.flatten() {
        let device = entry.path();
        if !is_usb_hid_keyboard(&device) {
            continue;
        }

        let (Some(bus), Some(number)) = (read_u16(&device, "busnum"), read_u16(&device, "devnum"))
        else {
            continue;
        };

        let node = machine.usb_device_node(bus, number);
        result = match OpenOptions::new().read(true).write(true).open(&node) {
            Ok(_) => return UsbAccess::Accessible,
            Err(error) if error.kind() == ErrorKind::PermissionDenied => {
                UsbAccess::PermissionDenied
            }
            Err(error) => UsbAccess::Error(format!(
                "Keyboard found but could not be opened: {}: {error}",
                node.display()
            )),
        };
    }

    result
}

fn is_usb_hid_keyboard(device: &Path) -> bool {
    read_hex(device, "idVendor") == Some(USB_HID_VENDOR_ID)
        && read_hex(device, "idProduct") == Some(USB_HID_PRODUCT_ID)
}

fn read_hex(device: &Path, attr: &str) -> Option<u16> {
    let raw = fs::read_to_string(device.join(attr)).ok()?;
    u16::from_str_radix(raw.trim(), 16).ok()
}

fn read_u16(device: &Path, attr: &str) -> Option<u16> {
    fs::read_to_string(device.join(attr))
        .ok()?
        .trim()
        .parse()
        .ok()
}

/// The Sunrex USB keyboard's lighting node, e.g. `/dev/hidraw1`: among the
/// hidraw devices of `05af:666a`, the first whose report descriptor opens on
/// the vendor Usage Page 0xFF02. The keyboard's typing interfaces are skipped.
pub fn sunrex_node(machine: &MachineRoot) -> Option<PathBuf> {
    let mut devices: Vec<PathBuf> = fs::read_dir(machine.hidraw_dir())
        .ok()?
        .flatten()
        .map(|entry| entry.path())
        .collect();
    devices.sort();
    devices
        .iter()
        .filter(|device| is_sunrex(device))
        .find(|device| {
            fs::read(device.join("device/report_descriptor"))
                .is_ok_and(|descriptor| first_usage_page(&descriptor) == Some(SUNREX_USAGE_PAGE))
        })
        .and_then(|device| Some(machine.hidraw_node(device.file_name()?.to_str()?)))
}

/// Whether hidraw device folder `device` belongs to the Sunrex keyboard, by
/// the `HID_ID=bus:vendor:product` line of its uevent.
fn is_sunrex(device: &Path) -> bool {
    let Ok(uevent) = fs::read_to_string(device.join("device/uevent")) else {
        return false;
    };
    uevent
        .lines()
        .filter_map(|line| line.strip_prefix("HID_ID="))
        .any(|id| {
            let mut parts = id.trim().split(':').skip(1);
            let mut next = || u32::from_str_radix(parts.next()?, 16).ok();
            (next(), next())
                == (
                    Some(SUNREX_VENDOR_ID.into()),
                    Some(SUNREX_PRODUCT_ID.into()),
                )
        })
}

/// The value of the first Usage Page item in a HID report descriptor.
fn first_usage_page(descriptor: &[u8]) -> Option<u32> {
    const LONG_ITEM: u8 = 0xFE;
    const USAGE_PAGE: u8 = 0x04; // tag 0, type Global
    let mut at = 0;
    while let Some(&prefix) = descriptor.get(at) {
        if prefix == LONG_ITEM {
            at += 3 + usize::from(*descriptor.get(at + 1)?);
            continue;
        }
        let size = [0, 1, 2, 4][usize::from(prefix & 0x03)];
        let data = descriptor.get(at + 1..at + 1 + size)?;
        if prefix & 0xFC == USAGE_PAGE {
            return Some(
                data.iter()
                    .rev()
                    .fold(0, |value, &byte| value << 8 | u32::from(byte)),
            );
        }
        at += 1 + size;
    }
    None
}

/// Whether the Sunrex USB keyboard's lighting node is there and this user may
/// write it. The node is opened write-only, the way [`HardwareTransport`] opens it.
pub fn sunrex_access(machine: &MachineRoot) -> UsbAccess {
    let Some(node) = sunrex_node(machine) else {
        return UsbAccess::Error(
            "no hidraw node has its lighting interface (Usage Page 0xFF02)".to_string(),
        );
    };
    match OpenOptions::new().write(true).open(&node) {
        Ok(_) => UsbAccess::Accessible,
        Err(error) if error.kind() == ErrorKind::PermissionDenied => UsbAccess::PermissionDenied,
        Err(error) => UsbAccess::Error(format!("{}: {error}", node.display())),
    }
}
