//! Draws the dashboard (layout C, "Settings list"), top to bottom:
//!
//! - [`header`]: brand, laptop model, Sense Interface, Lighting Backend;
//! - [`cards`]: CPU, GPU, Fans and Battery gauge cards;
//! - [`list`]: the scrollable settings list, grouped by section;
//! - [`preview`]: the keyboard preview, pinned below the list while a Lighting row is selected;
//! - [`unsupported`]: in its place, the "not supported yet" panel for a keyboard we can't drive;
//! - [`experimental`]: above the preview, a note while the Lighting Backend is experimental;
//! - [`footer`]: status on the left, key hints on the right;
//! - [`overlay`]: any modal, drawn over everything.
//!
//! Rendering only reads the [`App`]; the one thing it records is where clickable
//! things landed ([`App::record_hit`]) and the list's scroll position.

mod cards;
mod doctor;
mod experimental;
mod footer;
mod header;
mod list;
mod overlay;
mod preview;
mod unsupported;

use ratatui::prelude::*;
use ratatui::widgets::Paragraph;

use crate::app::App;
use crate::lighting::{Detection, LightingBackend};
use crate::settings::Section;
use crate::theme::Theme;

/// The smallest terminal the dashboard lays out in.
pub(crate) const MIN_WIDTH: u16 = 80;
pub(crate) const MIN_HEIGHT: u16 = 24;
/// From this width up, rows show their hint and the footer shows every key.
pub(crate) const WIDE: u16 = 110;
const CARDS_HEIGHT: u16 = 5;

pub(crate) fn draw(frame: &mut Frame, app: &App) {
    draw_dashboard(frame, app);
    app.color_mode.apply(frame.buffer_mut());
}

fn draw_dashboard(frame: &mut Frame, app: &App) {
    app.hits.borrow_mut().clear();
    let area = frame.area();
    if area.width < MIN_WIDTH || area.height < MIN_HEIGHT {
        too_small(frame, area);
        return;
    }

    let [head, cards, list, pinned, foot] = Layout::vertical([
        Constraint::Length(1),
        Constraint::Length(CARDS_HEIGHT),
        Constraint::Fill(1),
        Constraint::Length(pinned_height(app)),
        Constraint::Length(1),
    ])
    .areas(area);

    header::draw(frame, head, app);
    cards::draw(frame, cards, app);
    list::draw(frame, list, app);
    draw_pinned(frame, pinned, app);
    footer::draw(frame, foot, app);
    overlay::draw(frame, area, app);
}

/// Rows reserved below the list: the experimental note, then the keyboard
/// preview while a Lighting row is selected (or the unsupported panel).
fn pinned_height(app: &App) -> u16 {
    let note = if experimental(app).is_some() {
        experimental::HEIGHT
    } else {
        0
    };
    note + if preview_shown(app) {
        preview::HEIGHT
    } else if unsupported_keyboard(app) {
        unsupported::HEIGHT
    } else {
        0
    }
}

/// The experimental backend driving the keyboard, with where to report on it.
fn experimental(app: &App) -> Option<(LightingBackend, &'static str)> {
    let backend = app.detection.backend()?;
    Some((backend, backend.experimental()?))
}

fn preview_shown(app: &App) -> bool {
    app.settings.lighting.is_some()
        && app.selected_id().map(|id| id.section()) == Some(Section::Lighting)
}

fn unsupported_keyboard(app: &App) -> bool {
    app.scanned() && matches!(app.detection, Detection::Unsupported(_))
}

fn draw_pinned(frame: &mut Frame, area: Rect, app: &App) {
    let area = match experimental(app) {
        Some((backend, report_url)) => {
            let [note, rest] = Layout::vertical([
                Constraint::Length(experimental::HEIGHT),
                Constraint::Fill(1),
            ])
            .areas(area);
            experimental::draw(frame, note, backend, report_url);
            rest
        }
        None => area,
    };
    if let Detection::Unsupported(keyboard) = app.detection
        && unsupported_keyboard(app)
    {
        unsupported::draw(frame, area, keyboard);
    } else if let Some(lighting) = &app.settings.lighting
        && preview_shown(app)
    {
        preview::draw(frame, area.inner(Margin::new(2, 0)), lighting, app.clock);
    }
}

fn too_small(frame: &mut Frame, area: Rect) {
    let message = vec![
        Line::from(Span::styled(
            "◆ ARCH-SENSE",
            Style::new().fg(Theme::ACCENT).bold(),
        )),
        Line::raw(""),
        Line::from(Span::styled(
            format!(
                "Terminal is {}×{}, I need at least {MIN_WIDTH}×{MIN_HEIGHT}.",
                area.width, area.height
            ),
            Style::new().fg(Theme::SUB),
        )),
        Line::from(Span::styled(
            "Make me bigger, or press q to quit.",
            Style::new().fg(Theme::DIM),
        )),
    ];
    let height = message.len() as u16;
    let top = area.y + area.height.saturating_sub(height) / 2;
    let centred = Rect {
        y: top,
        height: height.min(area.height),
        ..area
    };
    frame.render_widget(
        Paragraph::new(message).alignment(Alignment::Center),
        centred,
    );
}
