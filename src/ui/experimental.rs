//! The note pinned below the list while the keyboard's Lighting Backend is
//! experimental: it says the backend is untested and where to report back.

use ratatui::prelude::*;
use ratatui::widgets::Paragraph;

use crate::lighting::LightingBackend;
use crate::theme::Theme;

/// Rows the note takes.
pub(super) const HEIGHT: u16 = 2;

pub(super) fn draw(frame: &mut Frame, area: Rect, backend: LightingBackend, report_url: &str) {
    let lines = vec![
        Line::from(Span::styled(
            format!(
                "Experimental: {} lighting is untested on a real keyboard.",
                backend.name()
            ),
            Style::new().fg(Theme::WARN).bold(),
        )),
        Line::from(vec![
            Span::styled("Does it work? Tell us at ", Style::new().fg(Theme::SUB)),
            Span::styled(
                report_url.to_owned(),
                Style::new().fg(Theme::ACCENT_ALT).underlined(),
            ),
        ]),
    ];
    frame.render_widget(Paragraph::new(lines), area.inner(Margin::new(2, 0)));
}
