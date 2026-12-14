//! The machine root: the one place that knows where things live on a Linux box.
//!
//! Every hardware read and write resolves its path through a [`MachineRoot`]. The
//! production root is `/`; tests and demo mode point it at a fake tree in a temp
//! directory (see [`crate::fixture`]). No other module spells out an absolute path.

use std::path::{Path, PathBuf};

/// Where Linuwu-Sense hangs its attribute folders.
const LINUWU_SENSE_DIR: &str = "/sys/module/linuwu_sense/drivers/platform:acer-wmi/acer-wmi";
const PREDATOR_SENSE_FOLDER: &str = "predator_sense";
const NITRO_SENSE_FOLDER: &str = "nitro_sense";
const TURBO_STATE: &str = "turbo_sense/turbo_state";
const PLATFORM_PROFILE: &str = "/sys/firmware/acpi/platform_profile";
const PLATFORM_PROFILE_CHOICES: &str = "/sys/firmware/acpi/platform_profile_choices";
const DMI_PRODUCT_NAME: &str = "/sys/class/dmi/id/product_name";
const HWMON_DIR: &str = "/sys/class/hwmon";
const CPU_THERMAL_ZONE_TEMP: &str = "/sys/class/thermal/thermal_zone0/temp";
const POWER_SUPPLY_DIR: &str = "/sys/class/power_supply";
const NVIDIA_SMI: &str = "/usr/bin/nvidia-smi";
const USB_DEVICES_DIR: &str = "/sys/bus/usb/devices";
const USB_DEVICE_NODES_DIR: &str = "/dev/bus/usb";
const STATE_DIR: &str = "/var/lib/arch-sense";
const PROC_SELF_STATUS: &str = "/proc/self/status";
const ETC_GROUP: &str = "/etc/group";
/// Where v1's pkexec self-installer put its files (v2 ships them in the package).
const UDEV_RULE: &str = "/etc/udev/rules.d/70-arch-sense.rules";
const PERMISSION_SERVICE: &str = "/etc/systemd/system/arch-sense-permissions.service";
const ETC_PASSWD: &str = "/etc/passwd";
const SYS_MODULE_DIR: &str = "/sys/module";
const FOUR_ZONE_FOLDER: &str = "four_zoned_kb";
const DMI_SYS_VENDOR: &str = "/sys/class/dmi/id/sys_vendor";
const KERNEL_RELEASE: &str = "/proc/sys/kernel/osrelease";
const PROC_VERSION: &str = "/proc/version";
const KERNEL_MODULES_DIR: &str = "/usr/lib/modules";
const DKMS_TREE: &str = "/var/lib/dkms";
/// Where packages install kernel module source for DKMS to build.
const USR_SRC: &str = "/usr/src";
/// DKMS's own settings, where module signing keys are configured.
const DKMS_FRAMEWORK_CONF: &str = "/etc/dkms/framework.conf";
/// The certificate DKMS signs modules with unless told otherwise, inside [`DKMS_TREE`].
const DKMS_MOK_CERT: &str = "mok.pub";
/// The EFI global variable whose last byte is 1 when Secure Boot is on.
const SECURE_BOOT_VAR: &str =
    "/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c";
const HIDRAW_DIR: &str = "/sys/class/hidraw";
/// Where the kernel puts device nodes, `hidrawN` among them.
const DEV_DIR: &str = "/dev";
/// Where a PH16-71 owner forces the Predator v4 quirk until upstream Linuwu-Sense
/// knows the model again (0x7375646F/Linuwu-Sense#152).
const PH16_71_MODPROBE_CONF: &str = "/etc/modprobe.d/linuwu-sense-ph16-71.conf";
/// Present when the Boot Restore unit is enabled (`systemctl enable arch-sense`).
const BOOT_RESTORE_LINK: &str = "/etc/systemd/system/multi-user.target.wants/arch-sense.service";
/// v1's permission service is enabled through this link.
const PERMISSION_SERVICE_LINK: &str =
    "/etc/systemd/system/multi-user.target.wants/arch-sense-permissions.service";

/// A base directory under which all well-known system paths resolve.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MachineRoot {
    root: PathBuf,
}

impl Default for MachineRoot {
    fn default() -> Self {
        Self::system()
    }
}

impl MachineRoot {
    /// The real machine: paths resolve exactly as written.
    pub fn system() -> Self {
        Self::new("/")
    }

    /// A machine whose filesystem starts at `root` (a fake tree for tests or demo mode).
    pub fn new(root: impl Into<PathBuf>) -> Self {
        Self { root: root.into() }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    fn resolve(&self, absolute: &str) -> PathBuf {
        self.root.join(absolute.trim_start_matches('/'))
    }

    /// Linuwu-Sense's platform device folder, which holds one folder per Sense Interface.
    pub fn linuwu_sense_dir(&self) -> PathBuf {
        self.resolve(LINUWU_SENSE_DIR)
    }

    /// The Predator Sense attribute folder.
    pub fn predator_sense_dir(&self) -> PathBuf {
        self.linuwu_sense_dir().join(PREDATOR_SENSE_FOLDER)
    }

    /// One attribute file of the Predator Sense Interface, e.g. `fan_speed`.
    pub fn predator_sense_attr(&self, name: &str) -> PathBuf {
        self.predator_sense_dir().join(name)
    }

    /// The Nitro Sense attribute folder (legacy Nitro and Nitro v4 alike).
    pub fn nitro_sense_dir(&self) -> PathBuf {
        self.linuwu_sense_dir().join(NITRO_SENSE_FOLDER)
    }

    /// The read-only Turbo indicator (`turbo_sense/turbo_state`).
    pub fn turbo_state(&self) -> PathBuf {
        self.linuwu_sense_dir().join(TURBO_STATE)
    }

    /// The ACPI platform profile (the Thermal Profile).
    pub fn platform_profile(&self) -> PathBuf {
        self.resolve(PLATFORM_PROFILE)
    }

    /// The Thermal Profile choices the firmware offers.
    pub fn platform_profile_choices(&self) -> PathBuf {
        self.resolve(PLATFORM_PROFILE_CHOICES)
    }

    /// The laptop's model name from DMI, e.g. `Predator PH16-71`.
    pub fn dmi_product_name(&self) -> PathBuf {
        self.resolve(DMI_PRODUCT_NAME)
    }

    /// The hwmon class folder, one `hwmonN` subfolder per sensor chip.
    pub fn hwmon_dir(&self) -> PathBuf {
        self.resolve(HWMON_DIR)
    }

    /// The thermal-zone fallback for CPU temperature.
    pub fn cpu_thermal_zone_temp(&self) -> PathBuf {
        self.resolve(CPU_THERMAL_ZONE_TEMP)
    }

    /// The power-supply class folder: batteries and mains adapters.
    pub fn power_supply_dir(&self) -> PathBuf {
        self.resolve(POWER_SUPPLY_DIR)
    }

    /// The `nvidia-smi` program, the GPU temperature fallback when hwmon has no GPU sensor.
    pub fn nvidia_smi(&self) -> PathBuf {
        self.resolve(NVIDIA_SMI)
    }

    /// The sysfs USB device folder, one subfolder per device and interface.
    pub fn usb_devices_dir(&self) -> PathBuf {
        self.resolve(USB_DEVICES_DIR)
    }

    /// The character device usbfs exposes for a USB device, e.g. `/dev/bus/usb/001/003`.
    pub fn usb_device_node(&self, bus: u16, device: u16) -> PathBuf {
        self.resolve(USB_DEVICE_NODES_DIR)
            .join(format!("{bus:03}"))
            .join(format!("{device:03}"))
    }

    /// Arch-Sense's own state folder, home of the Saved Lighting.
    pub fn state_dir(&self) -> PathBuf {
        self.resolve(STATE_DIR)
    }

    pub fn proc_self_status(&self) -> PathBuf {
        self.resolve(PROC_SELF_STATUS)
    }

    pub fn etc_group(&self) -> PathBuf {
        self.resolve(ETC_GROUP)
    }

    /// v1's self-installed udev rule, now a leftover the user may remove.
    pub fn udev_rule(&self) -> PathBuf {
        self.resolve(UDEV_RULE)
    }

    /// v1's self-installed permission service, now a leftover the user may remove.
    pub fn permission_service(&self) -> PathBuf {
        self.resolve(PERMISSION_SERVICE)
    }

    pub fn etc_passwd(&self) -> PathBuf {
        self.resolve(ETC_PASSWD)
    }

    /// A kernel module's folder, present while the module is loaded, e.g. `acer_wmi`.
    pub fn sys_module(&self, name: &str) -> PathBuf {
        self.resolve(SYS_MODULE_DIR).join(name)
    }

    /// The Four-Zone keyboard lighting folder Linuwu-Sense creates.
    pub fn four_zone_kb_dir(&self) -> PathBuf {
        self.linuwu_sense_dir().join(FOUR_ZONE_FOLDER)
    }

    /// The laptop's manufacturer from DMI, e.g. `Acer`.
    pub fn dmi_sys_vendor(&self) -> PathBuf {
        self.resolve(DMI_SYS_VENDOR)
    }

    /// The running kernel's release, e.g. `6.18.2-arch1-1`.
    pub fn kernel_release(&self) -> PathBuf {
        self.resolve(KERNEL_RELEASE)
    }

    /// The running kernel's banner, which names the compiler that built it.
    pub fn proc_version(&self) -> PathBuf {
        self.resolve(PROC_VERSION)
    }

    /// The installed modules of kernel `release`; `build/` inside holds its headers.
    pub fn kernel_modules_dir(&self, release: &str) -> PathBuf {
        self.resolve(KERNEL_MODULES_DIR).join(release)
    }

    /// DKMS's state tree: `<module>/<version>/<kernel>/<arch>/module/` per build.
    pub fn dkms_tree(&self) -> PathBuf {
        self.resolve(DKMS_TREE)
    }

    /// Installed module source, one `<module>-<version>/` (with `dkms.conf`) per
    /// package, whether or not DKMS has registered it yet.
    pub fn usr_src(&self) -> PathBuf {
        self.resolve(USR_SRC)
    }

    /// DKMS's settings file, where `mok_signing_key`/`mok_certificate` go.
    pub fn dkms_framework_conf(&self) -> PathBuf {
        self.resolve(DKMS_FRAMEWORK_CONF)
    }

    /// The certificate DKMS signs modules with by default.
    pub fn dkms_mok_cert(&self) -> PathBuf {
        self.dkms_tree().join(DKMS_MOK_CERT)
    }

    pub fn secure_boot_var(&self) -> PathBuf {
        self.resolve(SECURE_BOOT_VAR)
    }

    /// The hidraw class folder, one `hidrawN` per HID device.
    pub fn hidraw_dir(&self) -> PathBuf {
        self.resolve(HIDRAW_DIR)
    }

    /// The character device of hidraw device `name`, e.g. `/dev/hidraw1`.
    pub fn hidraw_node(&self, name: &str) -> PathBuf {
        self.resolve(DEV_DIR).join(name)
    }

    /// The modprobe options file that forces `predator_v4=1` on a PH16-71.
    pub fn ph16_71_modprobe_conf(&self) -> PathBuf {
        self.resolve(PH16_71_MODPROBE_CONF)
    }

    /// The symlink systemd creates when Boot Restore is enabled.
    pub fn boot_restore_link(&self) -> PathBuf {
        self.resolve(BOOT_RESTORE_LINK)
    }

    /// The symlink that enables v1's leftover permission service.
    pub fn permission_service_link(&self) -> PathBuf {
        self.resolve(PERMISSION_SERVICE_LINK)
    }
}
