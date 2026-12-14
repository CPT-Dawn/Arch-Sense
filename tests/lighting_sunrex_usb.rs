//! The Sunrex USB Lighting Backend (Jing-Mold `05af:666a`, experimental): the
//! feature reports that reach the keyboard's hidraw node for each Lighting Effect.
//!
//! The expected bytes are worked out by hand from the protocol notes in
//! docs/hardware.md, not computed the way the encoder computes them.

use arch_sense::fixture::FakeMachine;
use arch_sense::keyboard::{FeatureReport, RecordingTransport};
use arch_sense::lighting::{self, Colour, Lighting, LightingBackend, Rgb};

const HELLO: FeatureReport = [0x00, 0xB1, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x4E];
const SELECT: FeatureReport = [0x00, 0x08, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF5];
const RED: Rgb = Rgb::new(255, 0, 0);
const TEAL: Rgb = Rgb::new(0x12, 0x34, 0x56);

fn lighting(
    effect: &str,
    colour: Rgb,
    brightness: u8,
    speed: u8,
    direction: &'static str,
) -> Lighting {
    let backend = LightingBackend::SunrexUsb;
    let mut lighting = backend.default_lighting();
    lighting.effect = backend.effect(effect).expect(effect);
    lighting.colours = vec![Colour::Rgb(colour)];
    lighting.brightness = brightness;
    lighting.speed = speed;
    lighting.direction = direction;
    lighting
}

/// What `lighting` sends to a fake PH16-72: one transaction, to the vendor-page node.
fn reports(lighting: &Lighting) -> Vec<FeatureReport> {
    let fake = FakeMachine::builder()
        .sunrex_keyboard()
        .build()
        .expect("fake machine");
    let mut keyboard = RecordingTransport::default();
    lighting::apply(lighting, &fake.machine(), &mut keyboard).expect("apply succeeds");

    let features = keyboard.features();
    assert_eq!(features.len(), 1, "one transaction");
    let (node, reports) = features.into_iter().next().unwrap();
    assert_eq!(node, fake.machine().hidraw_node("hidraw1"));
    assert!(keyboard.sent().is_empty(), "nothing goes the USB HID way");
    reports
}

#[test]
fn static_red_at_full_brightness_matches_the_decompiled_driver() {
    let sent = reports(&lighting("Static", RED, 100, 0, "Normal"));

    assert_eq!(
        sent,
        vec![
            HELLO,
            SELECT,
            [0x00, 0x08, 0x02, 0x41, 0x0A, 0x64, 0x00, 0x00, 0x46],
            [0x00, 0x14, 0x00, 0x01, 0xFF, 0x00, 0x00, 0x00, 0xEB],
        ]
    );
}

#[test]
fn a_reversed_wave_sets_the_direction_and_wave_bytes() {
    // speed 100% is level 9, sent as 10 - 9 = 01; brightness 50% is 0x32.
    let sent = reports(&lighting("Wave", TEAL, 50, 100, "Reversed"));

    assert_eq!(
        sent[2..],
        [
            [0x00, 0x08, 0x02, 0x43, 0x01, 0x32, 0xE0, 0x02, 0x9D],
            // Wave picks its own colours, so the colour report carries black.
            [0x00, 0x14, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0xEA],
        ]
    );
}

#[test]
fn a_normal_wave_still_marks_itself_as_wave() {
    // speed 50% is level 5 (sent as 05); brightness 30% is 0x1E.
    let sent = reports(&lighting("Wave", TEAL, 30, 50, "Normal"));

    assert_eq!(
        sent[2],
        [0x00, 0x08, 0x02, 0x43, 0x05, 0x1E, 0x00, 0x01, 0x8E]
    );
}

#[test]
fn a_reversed_snake_sets_only_the_direction_byte() {
    let sent = reports(&lighting("Snake", TEAL, 100, 0, "Reversed"));

    assert_eq!(
        sent[2..],
        [
            [0x00, 0x08, 0x02, 0x44, 0x0A, 0x64, 0xE0, 0x00, 0x63],
            [0x00, 0x14, 0x00, 0x01, 0x12, 0x34, 0x56, 0x00, 0x4E],
        ]
    );
}

#[test]
fn breathing_has_no_direction_to_reverse() {
    let sent = reports(&lighting("Breathing", TEAL, 100, 0, "Reversed"));

    assert_eq!(
        sent[2],
        // !(0A + 00 + 00 + 64 + 42 + 0A) = !BA
        [0x00, 0x08, 0x02, 0x42, 0x0A, 0x64, 0x00, 0x00, 0x45]
    );
}

#[test]
fn off_is_its_own_effect_at_zero_brightness() {
    let sent = reports(&lighting("Off", TEAL, 80, 80, "Reversed"));

    assert_eq!(
        sent,
        vec![
            HELLO,
            SELECT,
            [0x00, 0x08, 0x02, 0x40, 0x0A, 0x00, 0x00, 0x00, 0xAB],
            [0x00, 0x14, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0xEA],
        ]
    );
}

#[test]
fn the_backend_offers_the_older_driver_effects_in_one_colour() {
    let backend = LightingBackend::SunrexUsb;
    let names: Vec<&str> = backend.effects().iter().map(|effect| effect.name).collect();

    assert_eq!(
        names,
        [
            "Off",
            "Static",
            "Breathing",
            "Wave",
            "Snake",
            "Neon",
            "Spot",
            "Stars",
            "Rainbow",
            "Slash",
            "Zoom"
        ]
    );
    let codes: Vec<u8> = backend.effects().iter().map(|effect| effect.code).collect();
    assert_eq!(
        codes,
        [
            0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A
        ]
    );
    assert_eq!(backend.directions(), ["Normal", "Reversed"]);
    assert_eq!(backend.zones(), 1);
    assert!(!backend.has_random_colour());
}

const SUNREX_ID: &str = "0003:000005AF:0000666A";

#[test]
fn the_lighting_node_is_the_one_on_the_vendor_page_0xff02() {
    let fake = FakeMachine::builder()
        .usb_device(0x05af, 0x666a)
        // The typing interface: Generic Desktop.
        .hidraw(0, SUNREX_ID, &[0x05, 0x01, 0x09, 0x06, 0xA1, 0x01])
        // Another vendor page on the same keyboard.
        .hidraw(1, SUNREX_ID, &[0x06, 0x00, 0xFF, 0x09, 0x01, 0xA1, 0x01])
        // Page 0xFF02, but a different keyboard.
        .hidraw(2, "0003:000005AF:0000766A", &[0x06, 0x02, 0xFF, 0x09, 0x01])
        // The lighting interface, its page written as a four-byte item.
        .hidraw(3, SUNREX_ID, &[0x07, 0x02, 0xFF, 0x00, 0x00, 0x09, 0x01])
        .build()
        .expect("fake machine");
    let mut keyboard = RecordingTransport::default();

    lighting::apply(
        &lighting("Static", RED, 100, 0, "Normal"),
        &fake.machine(),
        &mut keyboard,
    )
    .expect("apply succeeds");

    let nodes: Vec<_> = keyboard
        .features()
        .into_iter()
        .map(|(node, _)| node)
        .collect();
    assert_eq!(nodes, [fake.machine().hidraw_node("hidraw3")]);
}

#[test]
fn without_a_lighting_node_nothing_is_sent_and_the_error_says_why() {
    let fake = FakeMachine::builder()
        .usb_device(0x05af, 0x666a)
        .hidraw(0, SUNREX_ID, &[0x05, 0x01, 0x09, 0x06, 0xA1, 0x01])
        .build()
        .expect("fake machine");
    let mut keyboard = RecordingTransport::default();

    let error = lighting::apply(
        &lighting("Static", RED, 100, 0, "Normal"),
        &fake.machine(),
        &mut keyboard,
    )
    .expect_err("no node to send to");

    assert!(format!("{error:#}").contains("05af:666a"), "{error:#}");
    assert!(format!("{error:#}").contains("0xFF02"), "{error:#}");
    assert!(keyboard.features().is_empty());
}
