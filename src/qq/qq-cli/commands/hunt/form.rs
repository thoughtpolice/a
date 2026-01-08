// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The form `hunt run` shows when it is started without a range or without
//! a command to run.
//!
//! This file keeps what was typed and draws it. Reading keys from a terminal
//! and making sense of the values are the caller's, so the form depends on
//! nothing but the drawing library, and its tests run on a screen in memory.

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use ratatui::{
    Frame,
    layout::{Position, Rect},
    style::{Color, Modifier, Style},
    text::{Line, Span},
    widgets::{Block, Borders, Padding, Paragraph},
};

// -------------------------------------------------------------------------------------------------

/// A row of the form.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Field {
    Range,
    Command,
    Flake,
    Miss,
    MinChange,
    Threshold,
    MaxRuns,
}

const FIELDS: [Field; 7] = [
    Field::Range,
    Field::Command,
    Field::Flake,
    Field::Miss,
    Field::MinChange,
    Field::Threshold,
    Field::MaxRuns,
];

impl Field {
    fn label(self) -> &'static str {
        match self {
            Self::Range => "Revisions",
            Self::Command => "Command",
            Self::Flake => "Flake rate",
            Self::Miss => "Miss rate",
            Self::MinChange => "Min change",
            Self::Threshold => "Threshold",
            Self::MaxRuns => "Max runs",
        }
    }

    /// What an empty row shows in place of a value.
    fn placeholder(self) -> &'static str {
        match self {
            Self::Range => "e.g. trunk()..@",
            Self::Command => "e.g. ./test.sh",
            Self::MaxRuns => "no limit",
            _ => "",
        }
    }

    /// Rows that belong together are drawn together.
    fn group(self) -> u8 {
        match self {
            Self::Range | Self::Command => 0,
            Self::Flake | Self::Miss => 1,
            Self::MinChange | Self::Threshold | Self::MaxRuns => 2,
        }
    }

    /// Whether the row takes `c`. The rows for numbers take nothing else,
    /// so that a slip of the finger does not wait for the hunt to start to
    /// be told off.
    fn takes(self, c: char) -> bool {
        match self {
            Self::Range | Self::Command => !c.is_control(),
            Self::MaxRuns => c.is_ascii_digit(),
            Self::Flake | Self::Miss | Self::MinChange | Self::Threshold => {
                c.is_ascii_digit() || c == '.'
            }
        }
    }
}

/// How the hunt comes by one of the two rates of the test.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum RateChoice {
    /// It learns the rate from the runs.
    Learn,
    /// The rate is zero.
    Never,
    /// The user gives it.
    Known,
}

const CHOICES: [RateChoice; 3] = [RateChoice::Learn, RateChoice::Never, RateChoice::Known];

impl RateChoice {
    fn label(self) -> &'static str {
        match self {
            Self::Learn => "learn",
            Self::Never => "none",
            Self::Known => "fixed",
        }
    }
}

/// What the form holds, as text: the caller parses it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Values {
    pub range: String,
    /// The command and its arguments on one line, for [`split_command`].
    pub command: String,
    pub flake: RateChoice,
    /// Read only when `flake` is [`RateChoice::Known`].
    pub flake_rate: String,
    pub miss: RateChoice,
    pub miss_rate: String,
    /// Read only when `miss` is [`RateChoice::Learn`].
    pub min_change: String,
    /// Read unless both rates are [`RateChoice::Never`].
    pub threshold: String,
    /// Empty for no limit.
    pub max_runs: String,
}

/// What a key did.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Action {
    /// Nothing the caller has to act on.
    None,
    /// The focus moved away from this row.
    Left(Field),
    /// Enter: start the hunt with what the form holds.
    Submit,
    /// Esc or Ctrl-C.
    Cancel,
}

// -------------------------------------------------------------------------------------------------

/// A line of text being edited.
#[derive(Clone, Debug, Default)]
struct Text {
    chars: Vec<char>,
    /// Before which character the cursor is; `chars.len()` at the end.
    cursor: usize,
}

impl Text {
    fn new(value: &str) -> Self {
        let chars: Vec<char> = value.chars().collect();
        Self {
            cursor: chars.len(),
            chars,
        }
    }

    fn value(&self) -> String {
        self.chars.iter().collect()
    }

    fn insert(&mut self, c: char) {
        self.chars.insert(self.cursor, c);
        self.cursor += 1;
    }

    fn backspace(&mut self) {
        if self.cursor > 0 {
            self.cursor -= 1;
            self.chars.remove(self.cursor);
        }
    }

    fn delete(&mut self) {
        if self.cursor < self.chars.len() {
            self.chars.remove(self.cursor);
        }
    }

    /// Removes the word before the cursor, and the spaces after it.
    fn kill_word(&mut self) {
        let mut start = self.cursor;
        while start > 0 && self.chars[start - 1] == ' ' {
            start -= 1;
        }
        while start > 0 && self.chars[start - 1] != ' ' {
            start -= 1;
        }
        self.chars.drain(start..self.cursor);
        self.cursor = start;
    }

    /// Applies an editing key. Returns whether the text changed.
    fn edit(&mut self, key: KeyEvent, takes: impl Fn(char) -> bool) -> bool {
        let before = self.chars.len();
        let ctrl = key.modifiers.contains(KeyModifiers::CONTROL);
        match key.code {
            KeyCode::Char('a') if ctrl => self.cursor = 0,
            KeyCode::Char('e') if ctrl => self.cursor = self.chars.len(),
            KeyCode::Char('u') if ctrl => {
                self.chars.drain(..self.cursor);
                self.cursor = 0;
            }
            KeyCode::Char('k') if ctrl => self.chars.truncate(self.cursor),
            KeyCode::Char('w') if ctrl => self.kill_word(),
            KeyCode::Char(c) if !ctrl && !key.modifiers.contains(KeyModifiers::ALT) => {
                if takes(c) {
                    self.insert(c);
                }
            }
            KeyCode::Backspace => self.backspace(),
            KeyCode::Delete => self.delete(),
            KeyCode::Left => self.cursor = self.cursor.saturating_sub(1),
            KeyCode::Right => self.cursor = (self.cursor + 1).min(self.chars.len()),
            KeyCode::Home => self.cursor = 0,
            KeyCode::End => self.cursor = self.chars.len(),
            _ => {}
        }
        self.chars.len() != before
    }

    /// The part of the text that fits in `width` columns, and the column
    /// the cursor is in. With `follow`, the part is one that has the cursor
    /// in it. Otherwise it is the start.
    fn window(&self, width: usize, follow: bool) -> (String, usize) {
        let mut start = 0;
        if follow {
            // One column stays free for the cursor itself.
            while columns(&self.chars[start..self.cursor]) >= width {
                start += 1;
            }
        }
        let mut shown = String::new();
        let mut used = 0;
        for &c in &self.chars[start..] {
            let wide = columns(&[c]);
            if used + wide > width {
                break;
            }
            used += wide;
            shown.push(c);
        }
        let column = columns(&self.chars[start..self.cursor.max(start)]);
        (shown, column)
    }
}

/// How many columns of the screen `chars` take.
fn columns(chars: &[char]) -> usize {
    let text: String = chars.iter().collect();
    Span::raw(text).width()
}

// -------------------------------------------------------------------------------------------------

/// The form: what each row holds, and which one the keys go to.
pub(crate) struct Form {
    /// How the program is called, for the command line the form spells out.
    program: String,
    /// What the rows hold when no option is given. A value that differs is
    /// one the command line has to say.
    defaults: Values,
    focus: Field,
    range: Text,
    command: Text,
    flake: RateChoice,
    flake_rate: Text,
    miss: RateChoice,
    miss_rate: Text,
    min_change: Text,
    threshold: Text,
    max_runs: Text,
    /// What the caller made of the range: how many revisions it is, or why
    /// it is none.
    range_note: Option<Result<String, String>>,
    /// What keeps the hunt from starting, and the row it is about.
    error: Option<(Field, String)>,
}

/// The rows of a form as lines to draw.
struct Rows {
    lines: Vec<Line<'static>>,
    /// Column and line of the cursor, on a row that is typed into.
    cursor: Option<(usize, usize)>,
    /// The lines of the row the keys go to: its own, and what is said
    /// under it.
    focus: std::ops::Range<usize>,
}

/// Where the values start, past the mark of the focused row and the labels.
const VALUE_COLUMN: usize = 2 + 12;

/// The most lines a remark under a row takes. An error from the revset
/// parser comes with a drawing of where it went wrong, and is long.
const REMARK_LINES: usize = 8;

impl Form {
    /// A form that holds `values`. `defaults` is what it would hold had no
    /// option been given.
    pub fn new(program: &str, values: Values, defaults: Values) -> Self {
        let focus = if values.range.trim().is_empty() {
            Field::Range
        } else {
            Field::Command
        };
        Self {
            program: program.to_owned(),
            defaults,
            focus,
            range: Text::new(&values.range),
            command: Text::new(&values.command),
            flake: values.flake,
            flake_rate: Text::new(&values.flake_rate),
            miss: values.miss,
            miss_rate: Text::new(&values.miss_rate),
            min_change: Text::new(&values.min_change),
            threshold: Text::new(&values.threshold),
            max_runs: Text::new(&values.max_runs),
            range_note: None,
            error: None,
        }
    }

    pub fn values(&self) -> Values {
        Values {
            range: self.range.value(),
            command: self.command.value(),
            flake: self.flake,
            flake_rate: self.flake_rate.value(),
            miss: self.miss,
            miss_rate: self.miss_rate.value(),
            min_change: self.min_change.value(),
            threshold: self.threshold.value(),
            max_runs: self.max_runs.value(),
        }
    }

    /// Says what is wrong with a row, and puts the focus on it.
    pub fn fail(&mut self, field: Field, message: String) {
        if self.shown(field) {
            self.focus = field;
        }
        if field == Field::Range {
            self.range_note = None;
        }
        self.error = Some((field, message));
    }

    /// Says what the range comes to, under its row. The focus stays.
    pub fn note_range(&mut self, note: Result<String, String>) {
        if matches!(&self.error, Some((Field::Range, _))) {
            self.error = None;
        }
        self.range_note = Some(note);
    }

    /// Whether the row has a say in the hunt as the others stand.
    fn shown(&self, field: Field) -> bool {
        match field {
            // The hunt gives up on a small change only where it learns how
            // often the bug hides.
            Field::MinChange => self.miss == RateChoice::Learn,
            // With nothing left to chance, every answer is certain.
            Field::Threshold => !self.is_bisect(),
            _ => true,
        }
    }

    fn is_bisect(&self) -> bool {
        self.flake == RateChoice::Never && self.miss == RateChoice::Never
    }

    fn text(&self, field: Field) -> &Text {
        match field {
            Field::Range => &self.range,
            Field::Command => &self.command,
            Field::Flake => &self.flake_rate,
            Field::Miss => &self.miss_rate,
            Field::MinChange => &self.min_change,
            Field::Threshold => &self.threshold,
            Field::MaxRuns => &self.max_runs,
        }
    }

    fn text_mut(&mut self, field: Field) -> &mut Text {
        match field {
            Field::Range => &mut self.range,
            Field::Command => &mut self.command,
            Field::Flake => &mut self.flake_rate,
            Field::Miss => &mut self.miss_rate,
            Field::MinChange => &mut self.min_change,
            Field::Threshold => &mut self.threshold,
            Field::MaxRuns => &mut self.max_runs,
        }
    }

    fn choice(&self, field: Field) -> RateChoice {
        if field == Field::Flake {
            self.flake
        } else {
            self.miss
        }
    }

    fn set_choice(&mut self, field: Field, choice: RateChoice) {
        if field == Field::Flake {
            self.flake = choice;
        } else {
            self.miss = choice;
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Keys

    pub fn on_key(&mut self, key: KeyEvent) -> Action {
        let ctrl = key.modifiers.contains(KeyModifiers::CONTROL);
        match key.code {
            KeyCode::Esc => return Action::Cancel,
            KeyCode::Char('c') if ctrl => return Action::Cancel,
            KeyCode::Enter => {
                self.error = None;
                return Action::Submit;
            }
            KeyCode::Tab | KeyCode::Down => return self.step(1),
            KeyCode::BackTab | KeyCode::Up => return self.step(-1),
            _ => {}
        }
        let field = self.focus;
        let changed = match field {
            Field::Flake | Field::Miss => self.choose(field, key),
            _ => self.text_mut(field).edit(key, |c| field.takes(c)),
        };
        if changed {
            self.touched(field);
        }
        Action::None
    }

    /// Text from the clipboard, which goes into the focused row whole: a
    /// line break in it is not the Enter that starts the hunt.
    pub fn paste(&mut self, text: &str) {
        let field = self.focus;
        if matches!(field, Field::Flake | Field::Miss) {
            self.set_choice(field, RateChoice::Known);
        }
        for c in text.chars() {
            let c = if c == '\n' || c == '\r' || c == '\t' {
                ' '
            } else {
                c
            };
            if field.takes(c) {
                self.text_mut(field).insert(c);
            }
        }
        self.touched(field);
    }

    /// What was said about a row is about what it held before.
    fn touched(&mut self, field: Field) {
        if matches!(&self.error, Some((about, _)) if *about == field) {
            self.error = None;
        }
        if field == Field::Range {
            self.range_note = None;
        }
    }

    fn step(&mut self, by: isize) -> Action {
        let rows: Vec<Field> = FIELDS
            .into_iter()
            .filter(|&field| self.shown(field))
            .collect();
        let from = self.focus;
        let at = rows.iter().position(|&field| field == from).unwrap_or(0);
        self.focus = rows[(at as isize + by).rem_euclid(rows.len() as isize) as usize];
        Action::Left(from)
    }

    /// A key on one of the two rows that choose how a rate is come by.
    /// Returns whether the row changed.
    fn choose(&mut self, field: Field, key: KeyEvent) -> bool {
        let choice = self.choice(field);
        let at = CHOICES
            .iter()
            .position(|&other| other == choice)
            .unwrap_or(0);
        let chosen = match key.code {
            KeyCode::Left => CHOICES[at.saturating_sub(1)],
            KeyCode::Right => CHOICES[(at + 1).min(CHOICES.len() - 1)],
            KeyCode::Char(' ') => CHOICES[(at + 1) % CHOICES.len()],
            // Starting to type a number says that the rate is known.
            KeyCode::Char(c) if field.takes(c) => {
                self.text_mut(field).insert(c);
                self.set_choice(field, RateChoice::Known);
                return true;
            }
            KeyCode::Backspace if choice == RateChoice::Known => {
                self.text_mut(field).backspace();
                return true;
            }
            _ => choice,
        };
        self.set_choice(field, chosen);
        chosen != choice
    }

    // ---------------------------------------------------------------------------------------------
    // What the form says

    /// What the focused row is for, and what its value does to the hunt.
    fn help(&self) -> String {
        let help = match (self.focus, self.choice(self.focus)) {
            (Field::Range, _) => {
                "Revset of the revisions that may contain the bug, e.g. trunk()..@ for \
                 everything since trunk. The command also runs on the parents of the range, \
                 to tell whether it already failed there."
            }
            (Field::Command, _) => {
                "Runs in the workspace root with each revision checked out. Exit codes: 0=pass, \
                 125=skip, 127=abort, other=fail. There is no shell, so wrap pipes and && in \
                 sh -c '...'."
            }
            (Field::Flake, RateChoice::Learn) => {
                "The flake rate is how often the command fails on a revision without the bug. \
                 The search estimates it from the runs. This is the safe default."
            }
            (Field::Flake, RateChoice::Never) => {
                "The command never fails without the bug. One failure then proves that a \
                 revision and its descendants have it, which saves runs. A single flake leads \
                 to a wrong answer."
            }
            (Field::Flake, RateChoice::Known) => {
                "Fraction of runs that fail without the bug. 0.1 is one run in ten. A rate set \
                 too low leads to a wrong answer, so choose learn if unsure."
            }
            (Field::Miss, RateChoice::Learn) => {
                "The miss rate is how often the command passes on a revision with the bug, as \
                 with a race. The search estimates it from the runs. This is the safe default."
            }
            (Field::Miss, RateChoice::Never) => {
                "The bug fails every run. One pass then proves that a revision and its \
                 ancestors are free of it, which halves the runs. If the bug is intermittent \
                 after all, the search reports no culprit or blames a later revision."
            }
            (Field::Miss, RateChoice::Known) => {
                "Fraction of runs that pass with the bug. 0.5 is a bug that fails half of the \
                 runs. This requires a flake rate of none or fixed. If unsure, set both rates \
                 to learn."
            }
            (Field::MinChange, _) => {
                "The search reports no culprit once it is confident that no revision changes the \
                 failure rate by this much. 0.2 is 20 percentage points, e.g. from 5% to 25%. A \
                 lower value finds rarer bugs and takes more runs. 0 turns this off."
            }
            (Field::Threshold, _) => {
                "The search ends when one answer reaches this probability. At 0.99, about 1 \
                 answer in 100 is wrong. A higher value takes more runs."
            }
            (Field::MaxRuns, _) => {
                "Stop after this many runs and list the most likely answers. Leave empty for \
                 no limit."
            }
        };
        if self.is_bisect() && matches!(self.focus, Field::Flake | Field::Miss) {
            format!("{help} With both rates at none, this is a traditional bisect.")
        } else {
            help.to_owned()
        }
    }

    /// The command that starts the same hunt without the form.
    pub fn command_line(&self) -> String {
        let mut words = vec![self.program.clone(), "hunt".to_owned(), "run".to_owned()];
        let range = self.range.value();
        let range = range.trim();
        words.push("-r".to_owned());
        words.push(if range.is_empty() {
            "<revisions>".to_owned()
        } else {
            quote(range)
        });
        if self.is_bisect() {
            words.push("--bisect".to_owned());
        } else {
            for (flag, choice, rate) in [
                ("-f", self.flake, &self.flake_rate),
                ("-m", self.miss, &self.miss_rate),
            ] {
                match choice {
                    RateChoice::Learn => {}
                    RateChoice::Never => words.extend([flag.to_owned(), "0".to_owned()]),
                    RateChoice::Known => {
                        let rate = rate.value();
                        words.push(flag.to_owned());
                        words.push(if rate.is_empty() {
                            "<rate>".to_owned()
                        } else {
                            rate
                        });
                    }
                }
            }
            let min_change = self.min_change.value();
            if self.shown(Field::MinChange)
                && !min_change.is_empty()
                && min_change != self.defaults.min_change
            {
                words.extend(["--min-change".to_owned(), min_change]);
            }
            let threshold = self.threshold.value();
            if !threshold.is_empty() && threshold != self.defaults.threshold {
                words.extend(["-t".to_owned(), threshold]);
            }
        }
        let max_runs = self.max_runs.value();
        if !max_runs.is_empty() {
            words.extend(["--max-runs".to_owned(), max_runs]);
        }
        // The command is a command line as it stands. Without a `--`, an
        // argument of it that starts with a dash would be read as an option
        // of this program.
        let command = self.command.value();
        let command = command.trim();
        let dashed = match split_command(command) {
            Ok(words) => words.iter().any(|word| word.starts_with('-')),
            Err(_) => command.split_whitespace().any(|word| word.starts_with('-')),
        };
        if dashed {
            words.push("--".to_owned());
        }
        words.push(if command.is_empty() {
            "<command>".to_owned()
        } else {
            command.to_owned()
        });
        words.join(" ")
    }

    // ---------------------------------------------------------------------------------------------
    // Drawing

    pub fn render(&self, frame: &mut Frame) {
        let area = frame.area();
        let inside = area.width.saturating_sub(2) as usize;
        let rows = self.rows(inside);
        // The text under the rows keeps a column clear of its frame.
        let text_width = inside.saturating_sub(2).max(1);
        let help = wrap(&self.help(), text_width);
        let command = wrap(&self.command_line(), text_width);

        // The rows come first and get what they need, then the help, then
        // the command. On a screen too short for all three, what comes
        // last is what goes: a frame with no room for a line is left out.
        let mut top = area.y;
        let mut left = area.height;
        let mut take = |lines: usize, least: u16| {
            let height = (lines as u16 + 2).min(left);
            let height = if height < least { 0 } else { height };
            let part = Rect::new(area.x, top, area.width, height);
            top += height;
            left -= height;
            part
        };
        let rows_area = take(rows.lines.len(), 0);
        let help_area = take(help.len(), 3);
        let command_area = take(command.len().min(3), 3);

        // On a screen too short for the rows themselves, the one the keys
        // go to stays in view, with what is said under it.
        let room = rows_area.height.saturating_sub(2) as usize;
        let scroll = rows.focus.end.saturating_sub(room).min(rows.focus.start);

        let key = Style::default().fg(Color::Cyan);
        frame.render_widget(
            Paragraph::new(rows.lines).scroll((scroll as u16, 0)).block(
                Block::default()
                    .borders(Borders::ALL)
                    .title(" New search ")
                    .title_bottom(Line::from(vec![
                        Span::styled(" Tab ↑↓", key),
                        Span::raw(" move  "),
                        Span::styled("←→", key),
                        Span::raw(" choose  "),
                        Span::styled("Enter", key),
                        Span::raw(" start  "),
                        Span::styled("Esc", key),
                        Span::raw(" cancel "),
                    ])),
            ),
            rows_area,
        );
        frame.render_widget(
            Paragraph::new(help.into_iter().map(Line::from).collect::<Vec<_>>()).block(
                Block::default()
                    .borders(Borders::ALL)
                    .padding(Padding::horizontal(1))
                    .title(format!(" {} ", self.focus.label())),
            ),
            help_area,
        );
        frame.render_widget(
            Paragraph::new(command.into_iter().map(Line::from).collect::<Vec<_>>()).block(
                Block::default()
                    .borders(Borders::ALL)
                    .padding(Padding::horizontal(1))
                    .title(" Equivalent command "),
            ),
            command_area,
        );

        // The cursor shows where typing goes. A row that is chosen from has
        // none.
        if let Some((column, line)) = rows.cursor
            && line >= scroll
        {
            let position = Position::new(
                rows_area.x + 1 + column as u16,
                rows_area.y + 1 + (line - scroll) as u16,
            );
            if rows_area.contains(position) {
                frame.set_cursor_position(position);
            }
        }
    }

    /// The rows as lines `width` columns wide.
    fn rows(&self, width: usize) -> Rows {
        let value_width = width.saturating_sub(VALUE_COLUMN).max(1);
        let mut lines = Vec::new();
        let mut cursor = None;
        let mut focus = 0..0;
        let mut group = 0;
        for field in FIELDS.into_iter().filter(|&field| self.shown(field)) {
            if field.group() != group {
                group = field.group();
                lines.push(Line::default());
            }
            let focused = field == self.focus;
            let label_style = if focused {
                Style::default()
                    .fg(Color::Cyan)
                    .add_modifier(Modifier::BOLD)
            } else {
                Style::default()
            };
            let mut spans = vec![
                Span::styled(if focused { "› " } else { "  " }, label_style),
                Span::styled(
                    format!("{:<1$}", field.label(), VALUE_COLUMN - 2),
                    label_style,
                ),
            ];
            let column = match field {
                Field::Flake | Field::Miss => self.choice_spans(field, focused, &mut spans),
                _ => self.text_spans(field, focused, value_width, &mut spans),
            };
            if focused && let Some(column) = column {
                cursor = Some((VALUE_COLUMN + column, lines.len()));
            }
            let first = lines.len();
            lines.push(Line::from(spans));

            let remark = match (&self.error, &self.range_note) {
                (Some((about, message)), _) if *about == field => {
                    Some((message.as_str(), Style::default().fg(Color::Red)))
                }
                (_, Some(Ok(note))) if field == Field::Range => {
                    Some((note.as_str(), Style::default().fg(Color::Green)))
                }
                (_, Some(Err(message))) if field == Field::Range => {
                    Some((message.as_str(), Style::default().fg(Color::Red)))
                }
                _ => None,
            };
            if let Some((remark, style)) = remark {
                for line in wrap(remark, value_width).into_iter().take(REMARK_LINES) {
                    lines.push(Line::from(vec![
                        Span::raw(" ".repeat(VALUE_COLUMN)),
                        Span::styled(line, style),
                    ]));
                }
            }
            if focused {
                focus = first..lines.len();
            }
        }
        Rows {
            lines,
            cursor,
            focus,
        }
    }

    /// Adds the value of a text row to `spans`. Returns the column the
    /// cursor is in, counted from where the value starts.
    fn text_spans(
        &self,
        field: Field,
        focused: bool,
        width: usize,
        spans: &mut Vec<Span<'static>>,
    ) -> Option<usize> {
        let text = self.text(field);
        if text.chars.is_empty() {
            spans.push(Span::styled(
                field.placeholder(),
                Style::default().fg(Color::DarkGray),
            ));
            return Some(0);
        }
        let (shown, column) = text.window(width, focused);
        spans.push(Span::raw(shown));
        Some(column)
    }

    /// Adds the choices of a rate row to `spans`, the chosen one marked as
    /// on a paper form. Returns the column of the cursor when there is a
    /// rate to type.
    fn choice_spans(
        &self,
        field: Field,
        focused: bool,
        spans: &mut Vec<Span<'static>>,
    ) -> Option<usize> {
        let chosen = self.choice(field);
        let mut column = 0;
        for choice in CHOICES {
            let (mark, style) = if choice != chosen {
                ("( )", Style::default().fg(Color::DarkGray))
            } else if focused {
                (
                    "(•)",
                    Style::default()
                        .fg(Color::Cyan)
                        .add_modifier(Modifier::BOLD),
                )
            } else {
                ("(•)", Style::default().add_modifier(Modifier::BOLD))
            };
            let label = format!("{mark} {}", choice.label());
            column += label.chars().count();
            spans.push(Span::styled(label, style));
            if choice != RateChoice::Known {
                spans.push(Span::raw("   "));
                column += 3;
            }
        }
        if chosen != RateChoice::Known {
            return None;
        }
        let rate = self.text(field).value();
        spans.push(Span::raw("  "));
        column += 2 + rate.chars().count();
        if rate.is_empty() {
            spans.push(Span::styled(
                "e.g. 0.1",
                Style::default().fg(Color::DarkGray),
            ));
        } else {
            spans.push(Span::raw(rate));
        }
        Some(column)
    }
}

// -------------------------------------------------------------------------------------------------

/// Breaks `text` into lines of at most `width` columns, at spaces. A line
/// that fits is left as it is, indentation and all: the revset parser draws
/// with it.
fn wrap(text: &str, width: usize) -> Vec<String> {
    let mut lines = Vec::new();
    for line in text.lines() {
        if Span::raw(line).width() <= width {
            lines.push(line.to_owned());
            continue;
        }
        let mut current = String::new();
        for word in line.split_whitespace() {
            let mut word = word.to_owned();
            let taken = Span::raw(current.as_str()).width();
            if taken > 0 && taken + 1 + Span::raw(word.as_str()).width() > width {
                lines.push(std::mem::take(&mut current));
            }
            // A word that is longer than a line is cut.
            while Span::raw(word.as_str()).width() > width {
                let cut: String = word.chars().take(width).collect();
                word = word.chars().skip(width).collect();
                lines.push(cut);
            }
            if !current.is_empty() {
                current.push(' ');
            }
            current.push_str(&word);
        }
        if !current.is_empty() {
            lines.push(current);
        }
    }
    lines
}

/// `word` as a shell takes it for one word.
pub(crate) fn quote(word: &str) -> String {
    let plain = |c: char| c.is_ascii_alphanumeric() || "_@%+=:,./-".contains(c);
    if !word.is_empty() && word.chars().all(plain) {
        word.to_owned()
    } else {
        format!("'{}'", word.replace('\'', r"'\''"))
    }
}

/// Splits a command line into the command and its arguments, as a shell
/// splits words: at blanks, with quotes and backslashes keeping a blank in
/// a word. Nothing else of a shell is here: no variables, no globs, no
/// pipes.
pub(crate) fn split_command(line: &str) -> Result<Vec<String>, String> {
    let mut words = Vec::new();
    let mut word: Option<String> = None;
    let mut chars = line.chars();
    while let Some(c) = chars.next() {
        match c {
            ' ' | '\t' | '\n' | '\r' => words.extend(word.take()),
            '\'' => {
                let word = word.get_or_insert_default();
                loop {
                    match chars.next() {
                        Some('\'') => break,
                        Some(c) => word.push(c),
                        None => return Err("Unclosed ' in the command".to_owned()),
                    }
                }
            }
            '"' => {
                let word = word.get_or_insert_default();
                loop {
                    match chars.next() {
                        Some('"') => break,
                        Some('\\') => match chars.next() {
                            Some(c @ ('"' | '\\')) => word.push(c),
                            Some(c) => word.extend(['\\', c]),
                            None => {
                                return Err("Unclosed \" in the command".to_owned());
                            }
                        },
                        Some(c) => word.push(c),
                        None => return Err("Unclosed \" in the command".to_owned()),
                    }
                }
            }
            '\\' => match chars.next() {
                Some(c) => word.get_or_insert_default().push(c),
                None => return Err("The command ends with an unfinished \\ escape".to_owned()),
            },
            c => word.get_or_insert_default().push(c),
        }
    }
    words.extend(word);
    Ok(words)
}

// -------------------------------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use ratatui::{Terminal, backend::TestBackend};

    use super::*;

    fn defaults() -> Values {
        Values {
            range: String::new(),
            command: String::new(),
            flake: RateChoice::Learn,
            flake_rate: String::new(),
            miss: RateChoice::Learn,
            miss_rate: String::new(),
            min_change: "0.2".to_owned(),
            threshold: "0.99".to_owned(),
            max_runs: String::new(),
        }
    }

    fn form() -> Form {
        Form::new("qq", defaults(), defaults())
    }

    fn key(code: KeyCode) -> KeyEvent {
        KeyEvent::new(code, KeyModifiers::NONE)
    }

    fn ctrl(c: char) -> KeyEvent {
        KeyEvent::new(KeyCode::Char(c), KeyModifiers::CONTROL)
    }

    fn type_in(form: &mut Form, text: &str) {
        for c in text.chars() {
            assert_eq!(form.on_key(key(KeyCode::Char(c))), Action::None);
        }
    }

    /// The form as a terminal of the given size shows it, a string a line.
    fn screen(form: &Form, width: u16, height: u16) -> Vec<String> {
        let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
        terminal.draw(|frame| form.render(frame)).unwrap();
        terminal
            .backend()
            .buffer()
            .content()
            .chunks(width as usize)
            .map(|cells| {
                let line: String = cells.iter().map(|cell| cell.symbol()).collect();
                line.trim_end().to_owned()
            })
            .collect()
    }

    /// A row as the form draws it: the label, then the value in its column.
    fn row(label: &str, value: &str) -> String {
        format!("{label:<0$}{value}", VALUE_COLUMN - 2)
    }

    fn line_with<'a>(screen: &'a [String], text: &str) -> &'a str {
        screen
            .iter()
            .find(|line| line.contains(text))
            .unwrap_or_else(|| panic!("no line with {text:?} in:\n{}", screen.join("\n")))
    }

    #[test]
    fn typing_fills_the_focused_row_and_tab_moves_on() {
        let mut form = form();
        type_in(&mut form, "trunk()..@");
        assert_eq!(
            form.on_key(key(KeyCode::Tab)),
            Action::Left(Field::Range),
            "the caller hears which row was left"
        );
        type_in(&mut form, "./test.sh --fast");
        assert_eq!(form.on_key(key(KeyCode::Up)), Action::Left(Field::Command));
        type_in(&mut form, "-");

        let values = form.values();
        assert_eq!(values.range, "trunk()..@-");
        assert_eq!(values.command, "./test.sh --fast");
        assert_eq!(values.flake, RateChoice::Learn);
        assert_eq!(values.min_change, "0.2");
    }

    #[test]
    fn a_form_that_has_a_range_starts_at_the_command() {
        let values = Values {
            range: "a..b".to_owned(),
            ..defaults()
        };
        let mut form = Form::new("qq", values, defaults());
        type_in(&mut form, "make");
        assert_eq!(form.values().command, "make");
        assert_eq!(form.values().range, "a..b");
    }

    #[test]
    fn the_cursor_moves_and_edits_inside_a_text() {
        let mut form = form();
        type_in(&mut form, "abc def");
        form.on_key(key(KeyCode::Left));
        form.on_key(key(KeyCode::Left));
        type_in(&mut form, "X");
        assert_eq!(form.values().range, "abc dXef");
        form.on_key(key(KeyCode::Backspace));
        form.on_key(key(KeyCode::Delete));
        assert_eq!(form.values().range, "abc df");
        form.on_key(key(KeyCode::Home));
        type_in(&mut form, ">");
        form.on_key(key(KeyCode::End));
        type_in(&mut form, "<");
        assert_eq!(form.values().range, ">abc df<");
        form.on_key(ctrl('w'));
        assert_eq!(form.values().range, ">abc ");
        form.on_key(ctrl('a'));
        form.on_key(key(KeyCode::Right));
        form.on_key(ctrl('k'));
        assert_eq!(form.values().range, ">");
        form.on_key(ctrl('e'));
        form.on_key(ctrl('u'));
        assert_eq!(form.values().range, "");
        // Keys with nothing to act on do nothing.
        form.on_key(key(KeyCode::Backspace));
        form.on_key(key(KeyCode::Left));
        form.on_key(ctrl('w'));
        assert_eq!(form.values().range, "");
    }

    #[test]
    fn arrows_choose_how_a_rate_is_come_by() {
        let mut form = form();
        form.on_key(key(KeyCode::Tab));
        form.on_key(key(KeyCode::Tab));
        assert_eq!(form.focus, Field::Flake);
        form.on_key(key(KeyCode::Right));
        assert_eq!(form.values().flake, RateChoice::Never);
        form.on_key(key(KeyCode::Right));
        form.on_key(key(KeyCode::Right));
        assert_eq!(
            form.values().flake,
            RateChoice::Known,
            "it stops at the last"
        );
        form.on_key(key(KeyCode::Char(' ')));
        assert_eq!(form.values().flake, RateChoice::Learn, "space goes round");
        form.on_key(key(KeyCode::Left));
        assert_eq!(form.values().flake, RateChoice::Learn);
        assert_eq!(form.values().miss, RateChoice::Learn, "the other row stays");
    }

    #[test]
    fn typing_a_number_on_a_rate_row_makes_the_rate_known() {
        let mut form = form();
        form.on_key(key(KeyCode::Tab));
        form.on_key(key(KeyCode::Tab));
        type_in(&mut form, "0.15x");
        let values = form.values();
        assert_eq!(values.flake, RateChoice::Known);
        assert_eq!(values.flake_rate, "0.15", "letters are not part of a rate");
        form.on_key(key(KeyCode::Backspace));
        assert_eq!(form.values().flake_rate, "0.1");
        assert!(form.command_line().contains("-f 0.1 "));
    }

    #[test]
    fn rows_for_numbers_take_only_numbers() {
        let mut form = form();
        form.on_key(key(KeyCode::BackTab));
        assert_eq!(form.focus, Field::MaxRuns, "going back from the first row");
        type_in(&mut form, "1e2.5 0");
        assert_eq!(form.values().max_runs, "1250");
        form.on_key(key(KeyCode::Up));
        assert_eq!(form.focus, Field::Threshold);
        form.on_key(ctrl('u'));
        type_in(&mut form, "0,95.");
        assert_eq!(form.values().threshold, "095.");
    }

    #[test]
    fn rows_with_no_say_are_neither_shown_nor_stopped_at() {
        let mut form = form();
        for _ in 0..3 {
            form.on_key(key(KeyCode::Down));
        }
        assert_eq!(form.focus, Field::Miss);
        form.on_key(key(KeyCode::Right));
        assert_eq!(form.values().miss, RateChoice::Never);
        let shown = screen(&form, 80, 30);
        assert!(!shown.iter().any(|line| line.contains("Min change")));
        line_with(&shown, "Threshold");
        form.on_key(key(KeyCode::Down));
        assert_eq!(form.focus, Field::Threshold, "the row in between is gone");

        // With both rates at never there is nothing left to be unsure of.
        form.on_key(key(KeyCode::Up));
        form.on_key(key(KeyCode::Up));
        form.on_key(key(KeyCode::Right));
        assert_eq!(form.values().flake, RateChoice::Never);
        let shown = screen(&form, 80, 30);
        assert!(!shown.iter().any(|line| line.contains("Threshold")));
        line_with(&shown, "qq hunt run -r <revisions> --bisect <command>");
        assert!(form.help().ends_with("this is a traditional bisect."));
        form.on_key(key(KeyCode::Down));
        form.on_key(key(KeyCode::Down));
        assert_eq!(form.focus, Field::MaxRuns);
        form.on_key(key(KeyCode::Down));
        assert_eq!(form.focus, Field::Range, "past the last row is the first");
    }

    #[test]
    fn enter_starts_the_hunt_and_escape_calls_it_off() {
        let mut form = form();
        assert_eq!(form.on_key(key(KeyCode::Enter)), Action::Submit);
        assert_eq!(form.on_key(key(KeyCode::Esc)), Action::Cancel);
        assert_eq!(form.on_key(ctrl('c')), Action::Cancel);
        // Neither is text.
        assert_eq!(form.values(), defaults());
    }

    #[test]
    fn the_screen_shows_the_rows_their_help_and_the_command() {
        let mut form = form();
        let shown = screen(&form, 80, 24);
        line_with(&shown, "New search");
        // An empty row says what could go there. The mark is on the row
        // the keys go to.
        line_with(
            &shown,
            &format!("› {}", row("Revisions", "e.g. trunk()..@")),
        );
        line_with(&shown, &format!("  {}", row("Command", "e.g. ./test.sh")));
        // A rate is chosen as on a paper form.
        line_with(
            &shown,
            &row("Flake rate", "(•) learn   ( ) none   ( ) fixed"),
        );
        line_with(&shown, &row("Min change", "0.2"));
        line_with(&shown, &row("Threshold", "0.99"));
        line_with(&shown, &row("Max runs", "no limit"));
        line_with(&shown, "Revset of the revisions that may contain the bug");
        line_with(&shown, "qq hunt run -r <revisions> <command>");
        line_with(&shown, "Enter start  Esc cancel");

        type_in(&mut form, "trunk()..@");
        form.on_key(key(KeyCode::Tab));
        type_in(&mut form, "./test.sh");
        let shown = screen(&form, 80, 24);
        line_with(&shown, "qq hunt run -r 'trunk()..@' ./test.sh");
        // The help is that of the row the keys go to.
        line_with(
            &shown,
            "Runs in the workspace root with each revision checked out",
        );
        line_with(&shown, &format!("› {}", row("Command", "./test.sh")));
    }

    #[test]
    fn the_cursor_is_where_typing_goes() {
        let mut form = form();
        let Rows {
            lines: rows,
            cursor,
            ..
        } = form.rows(78);
        assert_eq!(cursor, Some((VALUE_COLUMN, 0)), "at the start of the range");
        assert!(rows[0].to_string().contains("Revisions"));
        type_in(&mut form, "a..b");
        assert_eq!(form.rows(78).cursor, Some((VALUE_COLUMN + 4, 0)));
        form.on_key(key(KeyCode::Left));
        assert_eq!(form.rows(78).cursor, Some((VALUE_COLUMN + 3, 0)));

        // A row that is chosen from has a cursor only for a rate.
        form.on_key(key(KeyCode::Tab));
        form.on_key(key(KeyCode::Tab));
        assert_eq!(form.rows(78).cursor, None);
        type_in(&mut form, "0.3");
        let Rows {
            lines: rows,
            cursor,
            ..
        } = form.rows(78);
        let (column, line) = cursor.expect("a cursor after the rate");
        let row = rows[line].to_string();
        assert!(row.contains("Flake rate"));
        let before: String = row.chars().take(column).collect();
        assert!(before.ends_with("fixed  0.3"), "{before:?}");
    }

    #[test]
    fn a_text_longer_than_its_row_shows_the_part_with_the_cursor() {
        let mut form = form();
        let long: String = ('a'..='z').cycle().take(120).collect();
        type_in(&mut form, &long);
        let width = 60;
        let room = width - VALUE_COLUMN;
        let Rows {
            lines: rows,
            cursor,
            ..
        } = form.rows(width);
        let row = rows[0].to_string();
        assert!(
            row.ends_with(&long[long.len() - (room - 1)..]),
            "the end is in view: {row:?}"
        );
        assert_eq!(
            cursor,
            Some((width - 1, 0)),
            "the cursor is in the last column"
        );

        form.on_key(key(KeyCode::Home));
        let Rows {
            lines: rows,
            cursor,
            ..
        } = form.rows(width);
        assert!(rows[0].to_string().ends_with(&long[..room]));
        assert_eq!(cursor, Some((VALUE_COLUMN, 0)));

        // Out of focus, a row shows its start.
        form.on_key(key(KeyCode::End));
        form.on_key(key(KeyCode::Tab));
        assert!(
            form.rows(width).lines[0]
                .to_string()
                .ends_with(&long[..room])
        );
    }

    #[test]
    fn an_error_goes_under_its_row_and_takes_the_focus() {
        let mut form = form();
        type_in(&mut form, "a..b");
        form.on_key(key(KeyCode::Tab));
        form.fail(Field::Range, "Revision `a` doesn't exist".to_owned());
        assert_eq!(form.focus, Field::Range);
        let shown = screen(&form, 80, 24);
        let at = shown
            .iter()
            .position(|line| line.contains("Revisions"))
            .unwrap();
        assert!(shown[at + 1].contains("Revision `a` doesn't exist"));
        assert!(shown[at + 2].contains("Command"));

        // It is about what the row held, so a change to the row takes it
        // away. A change to another row does not.
        form.on_key(key(KeyCode::Tab));
        type_in(&mut form, "x");
        line_with(&screen(&form, 80, 24), "Revision `a` doesn't exist");
        form.on_key(key(KeyCode::Up));
        type_in(&mut form, "c");
        assert!(
            !screen(&form, 80, 24)
                .iter()
                .any(|line| line.contains("doesn't exist"))
        );
    }

    #[test]
    fn a_long_error_is_wrapped_and_a_drawing_is_kept() {
        let mut form = form();
        form.fail(
            Field::Command,
            "one two three four five six seven eight nine ten eleven twelve thirteen fourteen \
             fifteen\n --> 1:3\n  |\n1 | a(\n  |   ^---"
                .to_owned(),
        );
        let shown = screen(&form, 57, 30);
        let at = shown
            .iter()
            .position(|line| line.contains("Command"))
            .unwrap();
        let indent = " ".repeat(VALUE_COLUMN);
        // 55 columns inside the frame leave 41 for a remark.
        assert!(shown[at + 1].ends_with(&format!(
            "{indent}one two three four five six seven eight  │"
        )));
        assert!(
            shown[at + 2].contains(&format!("{indent}nine ten eleven twelve thirteen fourteen"))
        );
        assert!(shown[at + 3].contains(&format!("{indent}fifteen")));
        line_with(&shown, &format!("{indent} --> 1:3"));
        line_with(&shown, &format!("{indent}  |   ^---"));
    }

    #[test]
    fn the_note_on_the_range_lasts_until_the_range_changes() {
        let mut form = form();
        type_in(&mut form, "a..b");
        form.on_key(key(KeyCode::Tab));
        form.note_range(Ok("12 revisions".to_owned()));
        assert_eq!(form.focus, Field::Command, "a note leaves the focus alone");
        line_with(&screen(&form, 80, 24), "12 revisions");
        form.note_range(Err("Revision range is empty".to_owned()));
        let shown = screen(&form, 80, 24);
        line_with(&shown, "Revision range is empty");
        assert!(!shown.iter().any(|line| line.contains("12 revisions")));
        form.on_key(key(KeyCode::Up));
        form.on_key(key(KeyCode::Backspace));
        assert!(
            !screen(&form, 80, 24)
                .iter()
                .any(|line| line.contains("Revision range is empty"))
        );
    }

    #[test]
    fn a_paste_goes_into_the_row_whole() {
        let mut form = form();
        form.paste("trunk()..@\n");
        assert_eq!(
            form.values().range,
            "trunk()..@ ",
            "a line break is no Enter"
        );
        form.on_key(key(KeyCode::Tab));
        form.paste("make\ttest");
        assert_eq!(form.values().command, "make test");
        form.on_key(key(KeyCode::Tab));
        form.paste("0.25\n");
        let values = form.values();
        assert_eq!(
            (values.flake, values.flake_rate.as_str()),
            (RateChoice::Known, "0.25")
        );
    }

    #[test]
    fn the_command_line_says_what_differs_from_the_defaults() {
        let values = Values {
            range: "main..@-".to_owned(),
            command: "sh -c 'make && ./t'".to_owned(),
            flake: RateChoice::Known,
            flake_rate: "0.05".to_owned(),
            miss: RateChoice::Never,
            max_runs: "200".to_owned(),
            threshold: "0.95".to_owned(),
            ..defaults()
        };
        let form = Form::new("qq", values.clone(), defaults());
        assert_eq!(
            form.command_line(),
            "qq hunt run -r main..@- -f 0.05 -m 0 -t 0.95 --max-runs 200 -- sh -c 'make && ./t'"
        );

        // The smallest change is said only where it has a say.
        let learning = Values {
            miss: RateChoice::Learn,
            min_change: "0.1".to_owned(),
            threshold: "0.99".to_owned(),
            max_runs: String::new(),
            ..values
        };
        let form = Form::new("jj", learning, defaults());
        assert_eq!(
            form.command_line(),
            "jj hunt run -r main..@- -f 0.05 --min-change 0.1 -- sh -c 'make && ./t'"
        );
    }

    #[test]
    fn quote_leaves_plain_words_alone() {
        assert_eq!(quote("main..@-"), "main..@-");
        assert_eq!(quote("./test.sh"), "./test.sh");
        assert_eq!(quote("trunk()..@"), "'trunk()..@'");
        assert_eq!(quote("a b"), "'a b'");
        assert_eq!(quote("it's"), r"'it'\''s'");
        assert_eq!(quote(""), "''");
    }

    #[test]
    fn split_command_splits_as_a_shell_does() {
        let split = |line: &str| split_command(line).unwrap();
        assert_eq!(split("./test.sh"), ["./test.sh"]);
        assert_eq!(split("  make   -j4\ttest "), ["make", "-j4", "test"]);
        assert_eq!(split("sh -c 'make && ./t'"), ["sh", "-c", "make && ./t"]);
        assert_eq!(split(r#"a "b c" d\ e"#), ["a", "b c", "d e"]);
        assert_eq!(
            split(r#""say \"hi\"" 'it'\''s' "a\b""#),
            [r#"say "hi""#, "it's", r"a\b"]
        );
        assert_eq!(split("a '' b"), ["a", "", "b"], "an empty word is a word");
        assert_eq!(split("a'b'\"c\""), ["abc"], "quotes do not end a word");
        assert!(split("   ").is_empty());
        assert!(split_command("echo 'oops").is_err());
        assert!(split_command("echo \"oops").is_err());
        assert!(split_command("echo oops\\").is_err());
        // What `quote` writes, this reads back.
        for word in ["a b", "it's", "", "trunk()..@", r"back\slash"] {
            assert_eq!(split(&quote(word)), [word]);
        }
    }

    #[test]
    fn wrap_breaks_at_spaces_and_cuts_what_has_none() {
        assert_eq!(wrap("one two three", 7), ["one two", "three"]);
        assert_eq!(wrap("  kept as it is", 20), ["  kept as it is"]);
        assert_eq!(wrap("abcdefghij kl", 4), ["abcd", "efgh", "ij", "kl"]);
        assert_eq!(wrap("a\n\nb", 10), ["a", "", "b"]);
    }

    #[test]
    fn a_short_screen_keeps_the_rows_and_drops_the_rest() {
        let mut form = form();
        // 80 by 24 has room for all of it.
        let shown = screen(&form, 80, 24);
        line_with(&shown, "Equivalent command");
        line_with(&shown, &row("Max runs", "no limit"));

        // Eight lines under the range leave room for the rows and some of
        // the help.
        form.fail(Field::Range, "1\n2\n3\n4\n5\n6\n7\n8".to_owned());
        let shown = screen(&form, 80, 24);
        line_with(&shown, &row("Max runs", "no limit"));
        line_with(&shown, "Revset of the revisions");
        assert!(!shown.iter().any(|line| line.contains("Equivalent command")));

        // With no room for every row, the one the keys go to is in view,
        // and so is what is wrong with it.
        form.fail(Field::MaxRuns, "Enter a whole number above 0".to_owned());
        let shown = screen(&form, 80, 10);
        line_with(&shown, &format!("› {}", row("Max runs", "no limit")));
        line_with(&shown, "Enter a whole number above 0");
        line_with(&shown, "Enter start");
        assert!(
            !shown.iter().any(|line| line.contains("Revisions")),
            "the first rows are scrolled away"
        );
    }
}
