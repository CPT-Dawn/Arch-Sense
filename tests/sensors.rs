//! The gauge cards and Turbo indicator: what the dashboard shows from sensors.

mod common;

use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

use arch_sense::fixture::{FakeMachine, FakeMachineBuilder};
use arch_sense::keyboard::RecordingTransport;

use crossterm::event::KeyCode;

use common::Harness;

fn screen_of(laptop: FakeMachineBuilder) -> String {
    let fake = laptop.build().expect("fake machine");
    let mut app = Harness::start(&fake, RecordingTransport::default());
    app.wait_for_scan();
    app.screen()
}

fn cards(laptop: FakeMachineBuilder) -> String {
    let screen = screen_of(laptop);
    screen
        .lines()
        .skip(1)
        .take(5)
        .collect::<Vec<_>>()
        .join("\n")
}

#[test]
fn an_amd_laptop_shows_tctl_and_the_amdgpu_edge_temperature() {
    let cards = cards(
        FakeMachine::builder()
            .predator_sense()
            .amd_cpu(61)
            .amd_gpu(48),
    );

    assert!(cards.contains("61°C"), "{cards}");
    assert!(cards.contains("48°C"), "{cards}");
}

#[test]
fn an_intel_laptop_shows_the_package_temperature_not_the_nvme_drive() {
    let cards = cards(
        FakeMachine::builder()
            .predator_sense()
            .intel_cpu(55)
            .amd_gpu(44),
    );

    assert!(cards.contains("55°C"), "{cards}");
    assert!(!cards.contains("33°C"), "{cards}");
}

#[test]
fn an_nvidia_hwmon_sensor_gives_the_gpu_temperature() {
    let cards = cards(
        FakeMachine::builder()
            .predator_sense()
            .intel_cpu(55)
            .nvidia_hwmon_gpu(44),
    );

    assert!(cards.contains("44°C"), "{cards}");
}

#[test]
fn linuwus_unlabelled_acer_chip_maps_temp1_to_cpu_and_temp2_to_gpu_and_fans_in_order() {
    let cards = cards(
        FakeMachine::builder()
            .predator_sense()
            .acer_sensors(66, 59, 3100, 3300),
    );

    assert!(cards.contains("66°C"), "{cards}");
    assert!(cards.contains("59°C"), "{cards}");
    assert!(cards.contains("3100 / 3300 rpm"), "{cards}");
}

#[test]
fn nvidia_smi_fills_in_when_no_hwmon_sensor_belongs_to_the_gpu() {
    let cards = cards(
        FakeMachine::builder()
            .predator_sense()
            .intel_cpu(55)
            .nvidia_smi(71),
    );

    assert!(cards.contains("71°C"), "{cards}");
}

#[test]
fn hwmon_wins_over_nvidia_smi() {
    let cards = cards(
        FakeMachine::builder()
            .predator_sense()
            .intel_cpu(55)
            .amd_gpu(48)
            .nvidia_smi(90),
    );

    assert!(cards.contains("48°C"), "{cards}");
    assert!(!cards.contains("90°C"), "{cards}");
}

#[test]
fn a_gpu_with_no_sensor_at_all_says_unavailable() {
    let cards = cards(FakeMachine::builder().predator_sense().intel_cpu(55));

    assert!(cards.contains("unavailable"), "{cards}");
}

#[test]
fn the_battery_card_shows_charge_state_watts_and_the_charge_limit() {
    let cards = cards(
        FakeMachine::builder()
            .predator_sense()
            .battery(78, "Charging", 24_100_000),
    );

    for part in ["78%", "Charging", "24.1 W", "limit 80%"] {
        assert!(cards.contains(part), "{part:?} missing from\n{cards}");
    }
}

#[test]
fn a_discharging_battery_reads_as_on_battery() {
    let cards = cards(FakeMachine::builder().predator_sense().battery(
        41,
        "Discharging",
        9_800_000,
    ));

    assert!(cards.contains("41%"), "{cards}");
    assert!(cards.contains("On battery"), "{cards}");
    assert!(cards.contains("9.8 W"), "{cards}");
}

#[test]
fn a_laptop_without_a_battery_says_so() {
    let cards = cards(FakeMachine::builder().predator_sense());

    assert!(cards.contains("No battery"), "{cards}");
}

#[test]
fn the_turbo_indicator_shows_only_when_the_laptop_has_a_turbo_key() {
    let engaged = screen_of(FakeMachine::builder().predator_sense().turbo(true));
    let off = screen_of(FakeMachine::builder().predator_sense().turbo(false));
    let none = screen_of(FakeMachine::builder().predator_sense());

    let header = |screen: &str| screen.lines().next().unwrap_or_default().to_owned();
    assert!(header(&engaged).contains("TURBO"), "{}", header(&engaged));
    assert!(header(&off).contains("Turbo off"), "{}", header(&off));
    assert!(
        !header(&none).to_lowercase().contains("turbo"),
        "{}",
        header(&none)
    );
}

#[test]
fn an_intel_cpu_shows_the_package_not_whichever_core_is_listed_last() {
    // coretemp's Package and Cores score alike and sysfs order is arbitrary; the
    // Package is created last here so it isn't the last one listed.
    let cards = cards(FakeMachine::builder().predator_sense().hwmon(
        0,
        "coretemp",
        &[
            ("temp2_input", "51000"),
            ("temp2_label", "Core 0"),
            ("temp3_input", "52000"),
            ("temp3_label", "Core 4"),
            ("temp1_input", "80000"),
            ("temp1_label", "Package id 0"),
        ],
    ));

    assert!(cards.contains("80°C"), "{cards}");
}

#[test]
fn an_amd_gpu_shows_edge_not_whichever_sensor_is_listed_last() {
    let cards = cards(FakeMachine::builder().predator_sense().intel_cpu(55).hwmon(
        1,
        "amdgpu",
        &[
            ("temp3_input", "71000"),
            ("temp3_label", "mem"),
            ("temp2_input", "63000"),
            ("temp2_label", "junction"),
            ("temp1_input", "48000"),
            ("temp1_label", "edge"),
        ],
    ));

    assert!(cards.contains("48°C"), "{cards}");
}

#[test]
fn a_ryzen_laptop_with_an_nvidia_card_shows_the_dgpu_not_the_igpu() {
    // amdgpu is the integrated Radeon here; Linuwu-Sense's acer temp2 is the dGPU.
    let cards = cards(
        FakeMachine::builder()
            .predator_sense()
            .amd_cpu(60)
            .amd_gpu(41)
            .acer_sensors(60, 72, 2000, 2100),
    );

    assert!(cards.contains("72°C"), "{cards}");
    assert!(!cards.contains("41°C"), "{cards}");
}

#[test]
fn a_lone_gpu_fan_is_not_shown_as_the_cpu_fan() {
    let cards = cards(FakeMachine::builder().predator_sense().intel_cpu(55).hwmon(
        1,
        "amdgpu",
        &[("fan1_input", "1800")],
    ));

    assert!(cards.contains("— / 1800 rpm"), "{cards}");
}

#[test]
fn a_narrow_battery_card_never_shows_watts_without_their_unit() {
    let fake = FakeMachine::builder()
        .predator_sense()
        .battery(60, "Discharging", 45_200_000)
        .build()
        .expect("fake machine");
    let mut app = Harness::start_sized(&fake, RecordingTransport::default(), 80, 24);
    app.wait_until("the battery", |app| app.screen().contains("On battery"));

    assert!(app.screen().contains("On battery 45 W"), "{}", app.screen());
}

#[test]
fn a_hung_nvidia_smi_cannot_stall_the_hardware_worker() {
    let fake = FakeMachine::builder()
        .predator_sense()
        .intel_cpu(50)
        .nvidia_smi_hangs()
        .build()
        .expect("fake machine");
    let mut app = Harness::start(&fake, RecordingTransport::default());
    let started = Instant::now();
    app.wait_for_scan();
    assert!(
        started.elapsed() < Duration::from_secs(5),
        "first scan took {:?}",
        started.elapsed()
    );

    let screen = app.screen();
    let cards: String = screen
        .lines()
        .skip(1)
        .take(5)
        .collect::<Vec<_>>()
        .join("\n");
    assert!(cards.contains("unavailable"), "{cards}");

    let write_started = Instant::now();
    app.press(KeyCode::Right);
    let profile = fake.machine().platform_profile();
    app.wait_until("the profile write", |_| {
        fs::read_to_string(&profile).unwrap() == "performance"
    });
    assert!(
        write_started.elapsed() < Duration::from_secs(5),
        "write took {:?}",
        write_started.elapsed()
    );

    // The fake nvidia-smi wrote its own PID; any other `sleep 30` on the
    // machine (a build script, another program) is none of this test's business.
    let mut pid_file = fake.machine().nvidia_smi().into_os_string();
    pid_file.push(".pid");
    let pid = fs::read_to_string(&pid_file).expect("the fake nvidia-smi ran");
    let pid = pid.trim();
    assert!(
        !Path::new(&format!("/proc/{pid}")).exists(),
        "the timed-out nvidia-smi (pid {pid}) was not reaped"
    );
}
