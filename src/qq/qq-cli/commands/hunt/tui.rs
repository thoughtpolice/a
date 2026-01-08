// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

use std::io::{self, Stdout};
use std::time::Duration;

use crossterm::{
    ExecutableCommand,
    cursor::Show,
    event::{
        self, DisableBracketedPaste, EnableBracketedPaste, Event, KeyCode, KeyEvent, KeyEventKind,
        KeyModifiers,
    },
    terminal::{EnterAlternateScreen, LeaveAlternateScreen, disable_raw_mode, enable_raw_mode},
};
use ratatui::{
    Frame, Terminal,
    layout::{Constraint, Layout, Rect},
    style::{Color, Modifier, Style},
    text::{Line, Span},
    widgets::{Bar, BarChart, BarGroup, Block, Borders, Paragraph, Wrap},
};

use super::form::Form;

// -------------------------------------------------------------------------------------------------

/// What one run of the command said about a revision.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Outcome {
    Pass,
    Fail,
    /// The command could not judge the revision (exit status 125).
    Skip,
}

impl Outcome {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pass => "PASS",
            Self::Fail => "FAIL",
            Self::Skip => "SKIP",
        }
    }
}

/// A single log entry for the TUI history.
#[derive(Clone)]
pub(crate) struct LogEntry {
    pub iteration: usize,
    /// Where the run was, as shown to the user: "12/30", or "base".
    pub position: String,
    pub short_id: String,
    pub outcome: Outcome,
    /// The files on disk were not those of the revision when the run began.
    pub stale: bool,
}

/// Details about the culprit commit, if found.
#[derive(Clone)]
pub(crate) struct CulpritInfo {
    pub commit_id: String,
    pub change_id: String,
    pub description: String,
    pub author_name: String,
    pub author_email: String,
}

/// How the final verdict should read at a glance.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Tone {
    /// One revision is to blame.
    Culprit,
    /// Nothing in the range is.
    Clear,
    /// The hunt ended without naming a single revision.
    Unsure,
}

/// The verdict line of a finished hunt.
#[derive(Clone)]
pub(crate) struct Verdict {
    pub tone: Tone,
    /// A few words, shown in bold capitals.
    pub headline: String,
    pub detail: String,
    pub culprit: Option<CulpritInfo>,
}

/// Snapshot of hunt state passed to the TUI each iteration.
pub(crate) struct HuntSnapshot<'a> {
    /// The probability of each slot of the search being the culprit, with
    /// that of there being none in last place. Empty once the results
    /// contradict each other.
    pub posterior: &'a [f64],
    /// The most likely answer so far, as "base", a position, or
    /// "no-culprit", and its probability.
    pub leader: Option<(String, f64)>,
    /// The flake rate the search works with: the one given, or its
    /// estimate so far.
    pub flake_rate: f64,
    pub flake_rate_learned: bool,
    pub miss_rate: f64,
    pub miss_rate_learned: bool,
    pub threshold: f64,
    /// Number of revisions in the range. The search may have more slots,
    /// for the revisions the range starts from.
    pub num_suspects: usize,
    /// Position and short commit ID of the revision under test.
    pub current: Option<(String, String)>,
    pub iterations: usize,
    pub log: &'a [LogEntry],
    pub command: &'a str,
    /// Where the output of each run goes, since the screen is taken.
    pub log_dir: Option<&'a str>,
    /// Set once the hunt is over.
    pub verdict: Option<&'a Verdict>,
}

/// What the form has to hear about.
pub(crate) enum FormInput {
    Key(KeyEvent),
    /// Text from the clipboard, in one piece.
    Paste(String),
    /// The terminal changed size.
    Redraw,
}

/// What the user did since the last look.
#[derive(Default)]
pub(crate) struct Input {
    /// q, Esc or Ctrl-C.
    pub quit: bool,
    pub any_key: bool,
    pub resized: bool,
}

// -------------------------------------------------------------------------------------------------

pub(crate) struct HuntTui {
    terminal: Terminal<ratatui::backend::CrosstermBackend<Stdout>>,
    /// Whether the terminal is still ours to give back.
    active: bool,
}

impl HuntTui {
    pub fn new() -> io::Result<Self> {
        enable_raw_mode()?;
        let entered = io::stdout()
            .execute(EnterAlternateScreen)
            .map(drop)
            .and_then(|()| Terminal::new(ratatui::backend::CrosstermBackend::new(io::stdout())));
        match entered {
            Ok(terminal) => Ok(Self {
                terminal,
                active: true,
            }),
            Err(err) => {
                let _ = leave();
                Err(err)
            }
        }
    }

    pub fn draw(&mut self, snap: &HuntSnapshot) -> io::Result<()> {
        self.terminal.draw(|frame| render(frame, snap))?;
        Ok(())
    }

    pub fn draw_form(&mut self, form: &Form) -> io::Result<()> {
        self.terminal.draw(|frame| form.render(frame))?;
        Ok(())
    }

    /// Waits for the next thing the form has to act on.
    pub fn read_form_input(&mut self) -> io::Result<FormInput> {
        loop {
            match event::read()? {
                Event::Key(key) if key.kind != KeyEventKind::Release => {
                    return Ok(FormInput::Key(key));
                }
                Event::Paste(text) => return Ok(FormInput::Paste(text)),
                Event::Resize(..) => return Ok(FormInput::Redraw),
                _ => {}
            }
        }
    }

    /// Has the terminal hand over pasted text in one piece, so that a line
    /// break in it is not taken for Enter. A terminal that cannot do so
    /// sends the text as keys, as before.
    pub fn paste_in_one_piece(&mut self, on: bool) {
        let _ = if on {
            io::stdout().execute(EnableBracketedPaste).map(drop)
        } else {
            io::stdout().execute(DisableBracketedPaste).map(drop)
        };
    }

    /// Waits up to `wait` for input, then takes everything that is queued.
    ///
    /// Taking it all matters: a resize or a stray key ahead of a `q` would
    /// otherwise each cost a look, and looks can be a whole test run apart.
    pub fn poll(&mut self, mut wait: Duration) -> io::Result<Input> {
        let mut input = Input::default();
        while event::poll(wait)? {
            match event::read()? {
                Event::Key(key) if key.kind == KeyEventKind::Press => {
                    input.any_key = true;
                    input.quit |= is_quit(&key);
                }
                Event::Resize(..) => input.resized = true,
                _ => {}
            }
            wait = Duration::ZERO;
        }
        Ok(input)
    }

    /// Gives the terminal back. Later calls, the one on drop included, do
    /// nothing: leaving the alternate screen a second time puts the cursor
    /// back where the first one found it, on top of whatever was printed in
    /// between.
    pub fn restore(&mut self) -> io::Result<()> {
        if !std::mem::replace(&mut self.active, false) {
            return Ok(());
        }
        leave()
    }
}

impl Drop for HuntTui {
    fn drop(&mut self) {
        let _ = self.restore();
    }
}

/// Undoes what `HuntTui::new()` did to the terminal. Also for the signal
/// handler, which has no `HuntTui` to call.
pub(crate) fn leave() -> io::Result<()> {
    // The form may have asked for pastes in one piece. A program that ends
    // leaves that off, as it found it.
    let _ = io::stdout().execute(DisableBracketedPaste);
    let raw = disable_raw_mode();
    let screen = io::stdout()
        .execute(LeaveAlternateScreen)
        .and_then(|stdout| stdout.execute(Show))
        .map(drop);
    raw.and(screen)
}

/// Raw mode turns Ctrl-C from a signal into a key, so it has to be read as
/// one.
fn is_quit(key: &KeyEvent) -> bool {
    match key.code {
        KeyCode::Char('q') | KeyCode::Esc => true,
        KeyCode::Char('c') => key.modifiers.contains(KeyModifiers::CONTROL),
        _ => false,
    }
}

// -------------------------------------------------------------------------------------------------

fn render(frame: &mut Frame, snap: &HuntSnapshot) {
    let area = frame.area();

    let is_finished = snap.verdict.is_some();
    let has_culprit = snap
        .verdict
        .is_some_and(|verdict| verdict.culprit.is_some());

    // Header needs more room in the finished state for the result line which can wrap
    let header_height = if is_finished { 6 } else { 5 };

    let chunks = if has_culprit {
        Layout::vertical([
            Constraint::Length(header_height), // header
            Constraint::Length(7),             // culprit details
            Constraint::Length(8),             // distribution
            Constraint::Min(5),                // log
            Constraint::Length(1),             // footer
        ])
        .split(area)
    } else {
        Layout::vertical([
            Constraint::Length(header_height), // header
            Constraint::Length(0),             // culprit details (hidden)
            Constraint::Length(8),             // distribution
            Constraint::Min(5),                // log
            Constraint::Length(1),             // footer
        ])
        .split(area)
    };

    render_header(frame, chunks[0], snap);
    if has_culprit {
        render_culprit(frame, chunks[1], snap);
    }
    render_distribution(frame, chunks[2], snap);
    render_log(frame, chunks[3], snap);
    render_footer(frame, chunks[4], snap);
}

fn render_header(frame: &mut Frame, area: Rect, snap: &HuntSnapshot) {
    let (leader, max_prob) = match &snap.leader {
        Some((name, share)) => (format!(" at position {name}"), *share),
        None => (String::new(), 0.0),
    };

    let mut lines = vec![
        Line::from(vec![
            Span::styled("Suspects: ", Style::default().fg(Color::DarkGray)),
            Span::raw(format!("{}", snap.num_suspects)),
            Span::raw("  "),
            Span::styled("Flake rate: ", Style::default().fg(Color::DarkGray)),
            Span::raw(if snap.flake_rate_learned {
                format!("~{:.0}% (learned)", snap.flake_rate * 100.0)
            } else {
                format!("{:.1}%", snap.flake_rate * 100.0)
            }),
            Span::raw("  "),
            Span::styled("Miss rate: ", Style::default().fg(Color::DarkGray)),
            Span::raw(if snap.miss_rate_learned {
                format!("~{:.0}% (learned)", snap.miss_rate * 100.0)
            } else {
                format!("{:.1}%", snap.miss_rate * 100.0)
            }),
            Span::raw("  "),
            Span::styled("Threshold: ", Style::default().fg(Color::DarkGray)),
            Span::raw(format!("{:.0}%", snap.threshold * 100.0)),
        ]),
        Line::from(vec![
            Span::styled("Iterations: ", Style::default().fg(Color::DarkGray)),
            Span::raw(format!("{}", snap.iterations)),
            Span::raw("  "),
            Span::styled("Confidence: ", Style::default().fg(Color::DarkGray)),
            Span::styled(
                format!("{:.1}%", max_prob * 100.0),
                Style::default().fg(if max_prob >= snap.threshold {
                    Color::Green
                } else {
                    Color::Yellow
                }),
            ),
            Span::raw(leader),
        ]),
    ];

    // Current test line or final verdict
    match snap.verdict {
        None => {
            if let Some((position, id)) = &snap.current {
                lines.push(Line::from(vec![
                    Span::styled("Testing: ", Style::default().fg(Color::DarkGray)),
                    Span::styled(format!("{position} "), Style::default().fg(Color::Cyan)),
                    Span::raw(id.clone()),
                ]));
            }
        }
        Some(verdict) => {
            let color = match verdict.tone {
                Tone::Culprit => Color::Red,
                Tone::Clear => Color::Green,
                Tone::Unsure => Color::Yellow,
            };
            lines.push(Line::from(vec![
                Span::styled(
                    format!("{} ", verdict.headline),
                    Style::default().fg(color).add_modifier(Modifier::BOLD),
                ),
                Span::raw(verdict.detail.clone()),
            ]));
        }
    }

    let block = Block::default()
        .title(" jj hunt ")
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::Blue));
    let paragraph = Paragraph::new(lines)
        .block(block)
        .wrap(Wrap { trim: false });
    frame.render_widget(paragraph, area);
}

fn render_culprit(frame: &mut Frame, area: Rect, snap: &HuntSnapshot) {
    let Some(info) = snap.verdict.and_then(|verdict| verdict.culprit.as_ref()) else {
        return;
    };

    let first_line = info
        .description
        .lines()
        .next()
        .unwrap_or("(no description)");

    let lines = vec![
        Line::from(vec![
            Span::styled("Change:  ", Style::default().fg(Color::DarkGray)),
            Span::styled(info.change_id.clone(), Style::default().fg(Color::Magenta)),
            Span::raw("  "),
            Span::styled("Commit: ", Style::default().fg(Color::DarkGray)),
            Span::styled(info.commit_id.clone(), Style::default().fg(Color::Magenta)),
        ]),
        Line::from(vec![
            Span::styled("Author:  ", Style::default().fg(Color::DarkGray)),
            Span::raw(format!("{} <{}>", info.author_name, info.author_email)),
        ]),
        Line::from(vec![
            Span::styled("Description: ", Style::default().fg(Color::DarkGray)),
            Span::raw(first_line.to_string()),
        ]),
    ];

    let block = Block::default()
        .title(" Culprit ")
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::Red));
    let paragraph = Paragraph::new(lines)
        .block(block)
        .wrap(Wrap { trim: false });
    frame.render_widget(paragraph, area);
}

fn render_distribution(frame: &mut Frame, area: Rect, snap: &HuntSnapshot) {
    let block = Block::default()
        .title(" Distribution ")
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::DarkGray));
    // The last entry is the probability of there being no culprit. With
    // results that contradict each other there is no distribution to draw.
    let Some((no_culprit, probs)) = snap.posterior.split_last() else {
        frame.render_widget(block, area);
        return;
    };
    let n = probs.len();

    // Bucket the distribution into bins that fit the available width, one
    // column of which is the no-culprit bar's.
    let inner_width = area.width.saturating_sub(2) as usize; // account for borders
    let num_bins = inner_width.saturating_sub(1).min(n).max(1);
    let bin_size = n.div_ceil(num_bins);

    let mut bars: Vec<Bar> = Vec::with_capacity(num_bins + 1);
    for bin in 0..num_bins {
        let start = bin * bin_size;
        let end = ((bin + 1) * bin_size).min(n);
        if start >= n {
            break;
        }
        let sum: f64 = probs[start..end].iter().sum();
        // Scale to 0-1000 for bar height
        let value = (sum * 1000.0).round() as u64;
        bars.push(
            Bar::default()
                .value(value)
                .style(Style::default().fg(Color::Cyan)),
        );
    }

    // Add no-culprit bin
    let no_culprit_val = (no_culprit * 1000.0).round() as u64;
    bars.push(
        Bar::default()
            .value(no_culprit_val)
            .label(Line::from("∅"))
            .style(Style::default().fg(Color::DarkGray)),
    );

    let group = BarGroup::default().bars(&bars);

    let chart = BarChart::default()
        .block(block)
        .data(group)
        .bar_width(1)
        .bar_gap(0)
        .value_style(Style::default().fg(Color::Black).bg(Color::Black)); // hide value labels

    frame.render_widget(chart, area);
}

fn render_log(frame: &mut Frame, area: Rect, snap: &HuntSnapshot) {
    let inner_height = area.height.saturating_sub(2) as usize;
    let entries = snap.log;
    let start = entries.len().saturating_sub(inner_height);
    let position_width = entries.iter().map(|e| e.position.len()).max().unwrap_or(0);

    let lines: Vec<Line> = entries[start..]
        .iter()
        .map(|e| {
            let color = match e.outcome {
                Outcome::Pass => Color::Green,
                Outcome::Fail => Color::Red,
                Outcome::Skip => Color::Yellow,
            };
            let mut spans = vec![
                Span::styled(
                    format!("#{:<4} ", e.iteration),
                    Style::default().fg(Color::DarkGray),
                ),
                Span::styled(
                    format!("{:>position_width$} ", e.position),
                    Style::default().fg(Color::Cyan),
                ),
                Span::raw(format!("{} ", e.short_id)),
                Span::styled(e.outcome.as_str(), Style::default().fg(color)),
            ];
            if e.stale {
                spans.push(Span::styled(
                    "  (stale files in the working copy)",
                    Style::default().fg(Color::Yellow),
                ));
            }
            Line::from(spans)
        })
        .collect();

    let block = Block::default()
        .title(" Results ")
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::DarkGray));
    let paragraph = Paragraph::new(lines)
        .block(block)
        .wrap(Wrap { trim: false });
    frame.render_widget(paragraph, area);
}

fn render_footer(frame: &mut Frame, area: Rect, snap: &HuntSnapshot) {
    let text = if snap.verdict.is_some() {
        Line::from(Span::styled(
            "Press any key to exit",
            Style::default().fg(Color::DarkGray),
        ))
    } else {
        let mut spans = vec![
            Span::styled("q=quit", Style::default().fg(Color::DarkGray)),
            Span::raw("  "),
            Span::styled("cmd: ", Style::default().fg(Color::DarkGray)),
            Span::raw(snap.command),
        ];
        if let Some(log_dir) = snap.log_dir {
            spans.push(Span::raw("  "));
            spans.push(Span::styled(
                "output: ",
                Style::default().fg(Color::DarkGray),
            ));
            spans.push(Span::raw(log_dir));
        }
        Line::from(spans)
    };
    frame.render_widget(Paragraph::new(text), area);
}
