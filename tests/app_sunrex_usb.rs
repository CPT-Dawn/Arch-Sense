//! The PH16-72's Sunrex USB keyboard in the dashboard: an experimental backend
//! that says so, asks for a report on issue #3, and still drives the lighting.

mod common;

use std::time::Duration;

use arch_sense::fixture::{FakeMachine, FakeMachineBuilder};
use arch_sense::keyboard::RecordingTransport;
use arch_sense::lighting::{LightingBackend, saved};
use crossterm::event::KeyCode;

use common::Harness;

const ISSUE_3: &str = "https://github.com/CPT-Dawn/Arch-Sense/issues/3";
/// Longer than the lighting debounce.
const SETTLED: Duration = Duration::from_millis(400);

fn ph16_72() -> FakeMachineBuilder {
    FakeMachine::builder()
        .predator_sense()
        .sensors()
        .product_name("Predator PH16-72")
        .sunrex_keyboard()
}

// Fields drop in order: the app before the fake machine it writes into.
struct Started {
    app: Harness,
    keyboard: RecordingTransport,
    fake: FakeMachine,
}

fn start(width: u16, height: u16) -> Started {
    let fake = ph16_72().build().expect("fake machine");
    let keyboard = RecordingTransport::default();
    let mut app = Harness::start_sized(&fake, keyboard.clone(), width, height);
    app.wait_for_scan();
    Started {
        app,
        keyboard,
        fake,
    }
}

#[test]
fn the_header_marks_the_backend_experimental() {
    let mut started = start(140, 40);

    let header = started.app.screen().lines().next().unwrap().to_owned();

    assert!(
        header.contains("Sunrex USB keyboard (experimental)"),
        "{header}"
    );
}

#[test]
fn the_lighting_panel_says_it_is_untested_and_where_to_report() {
    for (width, height) in [(140, 40), (80, 24)] {
        let mut started = start(width, height);
        while started.app.selected_setting().as_deref() != Some("Effect") {
            started.app.press(KeyCode::Tab);
        }

        let screen = started.app.screen();

        assert!(screen.contains("untested on a real keyboard"), "{screen}");
        assert!(screen.contains(ISSUE_3), "{screen}");
        // The note stays when the selection leaves the Lighting section.
        started.app.press(KeyCode::Tab);
        assert!(
            started.app.screen().contains(ISSUE_3),
            "{}",
            started.app.screen()
        );
    }
}

#[test]
fn the_lighting_rows_follow_the_effect() {
    let mut started = start(140, 40);

    // Static white at 30% before anything is saved: no Speed, no Direction.
    let labels = started.app.setting_labels();
    assert!(labels.contains(&"Brightness".to_string()), "{labels:?}");
    assert!(!labels.contains(&"Speed".to_string()), "{labels:?}");
    assert!(!labels.contains(&"Direction".to_string()), "{labels:?}");
}

#[test]
fn changing_the_lighting_sends_feature_reports_and_saves_it() {
    let mut started = start(140, 40);
    while started.app.selected_setting().as_deref() != Some("Effect") {
        started.app.press(KeyCode::Tab);
    }

    started.app.press(KeyCode::Right); // Static → Breathing
    started.app.advance(SETTLED);
    let keyboard = started.keyboard.clone();
    started
        .app
        .wait_until("the feature reports", |_| !keyboard.features().is_empty());

    let (node, reports) = started.keyboard.features().last().cloned().unwrap();
    assert_eq!(node, started.fake.machine().hidraw_node("hidraw1"));
    assert_eq!(reports.len(), 4);
    assert_eq!(reports[2][3], 0x42, "Breathing's effect code");
    assert!(
        started.keyboard.sent().is_empty(),
        "nothing goes the USB HID way"
    );
    started.app.wait_until("the Saved Lighting", |_| {
        saved::load(&started.fake.machine())
            .ok()
            .flatten()
            .is_some_and(|lighting| lighting.backend == LightingBackend::SunrexUsb)
    });
}
