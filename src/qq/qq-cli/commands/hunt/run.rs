// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

use std::error::Error as _;
use std::fs::File;
use std::io::{self, IsTerminal as _, Write as _};
use std::num::NonZeroUsize;
use std::path::PathBuf;
use std::str::FromStr;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use jj_cli::{
    cleanup_guard::CleanupGuard,
    cli_util::{
        CommandHelper, RevisionArg, WorkspaceCommandHelper, WorkspaceCommandTransaction,
        short_change_hash, short_commit_hash,
    },
    command_error::{CommandError, ErrorHint, cli_error, user_error, user_error_with_message},
    ui::Ui,
};
use jj_lib::backend::{ChangeId, CommitId};
use jj_lib::commit::Commit;
use jj_lib::object_id::ObjectId as _;
use jj_lib::op_store::RefTarget;
use jj_lib::repo::Repo as _;
use noisy_search::{Conclusion, Hunt as Search, Hypothesis, Noise, Rate};

use super::exec::{Evaluation, Interrupt, TestCommand};
use super::form::{self, Action, Field, Form, RateChoice, Values};
use super::suspects::{History, Suspects, resolve_suspects};
use super::tui::{
    self, CulpritInfo, FormInput, HuntSnapshot, HuntTui, LogEntry, Outcome, Tone, Verdict,
};

// -------------------------------------------------------------------------------------------------

/// Run a flake-aware bisection to find a bug-introducing commit.
///
/// Finds the culprit even when the test is flaky. A traditional bisect
/// trusts every result. This search treats each run of the command as
/// evidence that may be wrong, and weighs it with Bayesian inference.
///
/// Two rates describe an unreliable test. The flake rate is how often the
/// command fails on a revision without the bug. The miss rate is how often
/// it passes on a revision with the bug, as with a race. By default the
/// search estimates both from the runs and reports the revision where the
/// failure rate changes. If no revision changes it by `--min-change` or
/// more, it reports no culprit.
///
/// Known rates save runs. `--miss-rate 0` says the bug fails every run,
/// which halves the runs. `--flake-rate 0` says the command never fails
/// without the bug. `--bisect` sets both, which is a traditional bisect.
///
/// A revision has the bug if it is the culprit or descends from it, so the
/// range can contain merges and side branches.
///
/// The search also tests the parents of the range. If the command already
/// fails there, it reports that the culprit is older than the range.
///
/// The working copy is restored when the search ends, including when it
/// fails or is canceled.
///
/// In a terminal, running without `--range` or without a command opens a
/// form that asks for them and for the other options.
#[derive(clap::Args, Clone, Debug)]
pub(crate) struct RunArgs {
    /// Range of revisions to search (e.g., "trunk()..@")
    #[arg(long, short, value_name = "REVSETS")]
    range: Vec<RevisionArg>,

    /// Command to run for each revision
    ///
    /// Exit codes: 0=pass, 125=skip, 127=abort, other=fail
    ///
    /// The command runs in the workspace root with the revision checked out,
    /// and a relative path to it is resolved from there. Exit with 125 for a
    /// revision that cannot be tested, such as one that does not build. If
    /// skips keep the search from separating the culprit from its
    /// neighbors, it lists all of them.
    ///
    /// `$JJ_HUNT_TARGET` holds the commit ID under test. `$JJ_HUNT_POSITION`
    /// holds its position in the range, counted from 1 with parents before
    /// children, or 0 for a revision before the range.
    command: Option<String>,

    /// Arguments to pass to the command
    ///
    /// Hint: Use a `--` separator to allow passing arguments starting with `-`.
    args: Vec<String>,

    /// Flake rate in [0, 1), or `learn`
    ///
    /// Probability that the command fails on a revision without the bug.
    /// `learn` estimates it from the runs. Use 0 for a command that never
    /// flakes. One failure then proves that a revision and its descendants
    /// have the bug.
    #[arg(long, short = 'f', value_name = "RATE|learn", default_value = "learn")]
    flake_rate: RateArg,

    /// Miss rate in [0, 1), or `learn`
    ///
    /// Probability that the command passes on a revision with the bug.
    /// `learn` estimates it from the runs. Use 0 for a bug that fails every
    /// run. One pass then proves that a revision and its ancestors are free
    /// of the bug, which halves the runs. If the bug is intermittent after
    /// all, the search reports no culprit or blames a later revision.
    ///
    /// A nonzero miss rate requires a numeric `--flake-rate`. If unsure,
    /// omit both, because a rate set too low leads to a wrong answer.
    ///
    /// With a learned miss rate, the search looks for a revision that
    /// changes the failure rate. It reports no culprit once it is confident
    /// that no revision changes it by `--min-change` or more. A flakier command
    /// takes more runs to get there.
    #[arg(long, short = 'm', value_name = "RATE|learn", default_value = "learn")]
    miss_rate: RateArg,

    /// Smallest change in the failure rate to look for, in [0, 1) [default:
    /// 0.2]
    ///
    /// Only applies with a learned miss rate. The search reports no culprit
    /// once it is confident that no revision changes the failure rate by
    /// this much. 0.2 is 20 percentage points, such as a failure rate that
    /// goes from 5% to 25%.
    ///
    /// A smaller value finds rarer bugs and takes more runs to report no
    /// culprit. A larger value stops sooner and can miss a bug that changes
    /// the failure rate by less. With 0 the search runs until it finds a
    /// culprit, reaches `--max-runs` or is stopped.
    #[arg(long, value_name = "CHANGE")]
    min_change: Option<f64>,

    /// Trust every result, like a traditional bisect
    ///
    /// Same as `--flake-rate 0 --miss-rate 0 --threshold 1`. Takes about
    /// log2(N) runs for N revisions. One wrong result leads to a wrong
    /// answer.
    #[arg(long, conflicts_with_all = ["flake_rate", "miss_rate", "min_change", "threshold"])]
    bisect: bool,

    /// Stop after this many runs of the command
    ///
    /// A search with no result by then lists its most likely answers and
    /// exits with an error. There is no limit by default.
    #[arg(long, value_name = "N")]
    max_runs: Option<NonZeroUsize>,

    /// Confidence threshold for termination, in (0.5, 1]
    ///
    /// The search ends when one answer reaches this probability.
    #[arg(long, short = 't', default_value = DEFAULT_THRESHOLD)]
    threshold: f64,

    /// Disable interactive TUI and use plain line-by-line output
    ///
    /// This is the default when not attached to a terminal. In plain mode
    /// the command's output goes to the terminal. With the TUI, the output
    /// of each run goes to a log file.
    #[arg(long)]
    no_tui: bool,

    /// Don't restore the working copy after the search finishes
    #[arg(long)]
    no_restore: bool,
}

impl RunArgs {
    /// The arguments with `--bisect` spelled out.
    fn settled(mut self) -> Self {
        if self.bisect {
            self.flake_rate = RateArg::Fixed(0.0);
            self.miss_rate = RateArg::Fixed(0.0);
            self.threshold = 1.0;
        }
        self
    }

    /// The change in the failure rate below which a hunt that learns the
    /// miss rate stops looking. There is none for a hunt that is told the
    /// miss rate, or that was told not to stop on this.
    fn min_change(&self) -> Option<f64> {
        if self.miss_rate != RateArg::Learn {
            return None;
        }
        Some(self.min_change.unwrap_or(DEFAULT_MIN_CHANGE)).filter(|&change| change > 0.0)
    }

    /// What the command line left out that a hunt cannot do without.
    fn missing(&self) -> Option<&'static str> {
        match (self.range.is_empty(), self.command.is_none()) {
            (false, false) => None,
            (true, false) => Some("`--range`"),
            (false, true) => Some("the command to run"),
            (true, true) => Some("`--range` and the command to run"),
        }
    }

    /// The command to run. A hunt that got as far as running it has one,
    /// from the command line or from the form.
    fn program(&self) -> &str {
        self.command.as_deref().unwrap_or_default()
    }

    /// Checks the options against each other. An error comes with the row
    /// of the form it is about.
    fn validate(&self) -> Result<(), (Field, CommandError)> {
        // A test that always fails moves no probability, so the hunt would
        // run it forever.
        if let RateArg::Fixed(flake_rate) = self.flake_rate
            && !(0.0..1.0).contains(&flake_rate)
        {
            return Err((
                Field::Flake,
                user_error(format!(
                    "Flake rate must be at least 0.0 and below 1.0, got {flake_rate}"
                )),
            ));
        }
        // A test that always passes is no better.
        if let RateArg::Fixed(miss_rate) = self.miss_rate
            && !(0.0..1.0).contains(&miss_rate)
        {
            return Err((
                Field::Miss,
                user_error(format!(
                    "Miss rate must be at least 0.0 and below 1.0, got {miss_rate}"
                )),
            ));
        }
        // A miss rate that is given and wrong does the most harm next to a
        // flake rate that is still being learned: the hunt fits the flake
        // rate to the wrong miss rate. In simulated hunts that named the
        // wrong revision more often than learning both rates did, and took
        // more runs over it.
        if let RateArg::Fixed(miss_rate) = self.miss_rate
            && miss_rate > 0.0
            && self.flake_rate == RateArg::Learn
        {
            return Err((
                Field::Flake,
                user_error("A nonzero miss rate cannot be combined with a learned flake rate")
                    .hinted("Set `--flake-rate` too, or omit both rates to learn them."),
            ));
        }
        // The two rates are how often the test fails without the bug, and
        // one minus how often it fails with it. Where those meet or cross, a
        // failure says nothing about the bug, or speaks against it.
        if let (RateArg::Fixed(flake_rate), RateArg::Fixed(miss_rate)) =
            (self.flake_rate, self.miss_rate)
            && flake_rate + miss_rate >= 1.0
        {
            return Err((
                Field::Miss,
                user_error("The flake rate and the miss rate must add up to less than 1.0")
                    .hinted("At 1.0 or above, a failure is no evidence of the bug."),
            ));
        }
        if let Some(min_change) = self.min_change {
            // At 1.0 no two rates are that far apart, and the hunt would end
            // before its first run.
            if !(0.0..1.0).contains(&min_change) {
                return Err((
                    Field::MinChange,
                    user_error(format!(
                        "Min change must be at least 0.0 and below 1.0, got {min_change}"
                    )),
                ));
            }
            // A hunt that is told the miss rate takes it at its word, and
            // settles on "no culprit" without this.
            if self.miss_rate != RateArg::Learn {
                return Err((
                    Field::MinChange,
                    user_error("`--min-change` requires a learned miss rate")
                        .hinted("Remove `--min-change` or `--miss-rate`."),
                ));
            }
        }
        // Up to 1 / (suspects + 1) is met before any test runs, and below a
        // half two revisions can meet it at once.
        if !(self.threshold > 0.5 && self.threshold <= 1.0) {
            return Err((
                Field::Threshold,
                user_error(format!(
                    "Threshold must be above 0.5 and at most 1.0, got {}",
                    self.threshold
                )),
            ));
        }
        // A result that may be wrong never rules anything out for good, and
        // a flake rate that is learned never comes down to nothing.
        if self.threshold == 1.0
            && (self.flake_rate != RateArg::Fixed(0.0) || self.miss_rate != RateArg::Fixed(0.0))
        {
            return Err((
                Field::Threshold,
                user_error("A threshold of 1.0 requires a flake rate and a miss rate of 0.0"),
            ));
        }
        Ok(())
    }

    /// What the form holds when no option is given.
    fn form_defaults() -> Values {
        Values {
            range: String::new(),
            command: String::new(),
            flake: RateChoice::Learn,
            flake_rate: String::new(),
            miss: RateChoice::Learn,
            miss_rate: String::new(),
            min_change: DEFAULT_MIN_CHANGE.to_string(),
            threshold: DEFAULT_THRESHOLD.to_owned(),
            max_runs: String::new(),
        }
    }

    /// The options as the form shows them.
    fn to_form(&self) -> Values {
        let rate = |rate: RateArg| match rate {
            RateArg::Learn => (RateChoice::Learn, String::new()),
            RateArg::Fixed(0.0) => (RateChoice::Never, String::new()),
            RateArg::Fixed(rate) => (RateChoice::Known, rate.to_string()),
        };
        let (flake, flake_rate) = rate(self.flake_rate);
        let (miss, miss_rate) = rate(self.miss_rate);
        Values {
            // Several ranges are searched as one.
            range: match self.range.as_slice() {
                [range] => range.as_ref().to_owned(),
                ranges => ranges
                    .iter()
                    .map(|range| format!("({})", range.as_ref()))
                    .collect::<Vec<_>>()
                    .join(" | "),
            },
            command: self
                .command
                .iter()
                .chain(&self.args)
                .map(|word| form::quote(word))
                .collect::<Vec<_>>()
                .join(" "),
            flake,
            flake_rate,
            miss,
            miss_rate,
            min_change: self
                .min_change
                .map_or(Self::form_defaults().min_change, |change| {
                    change.to_string()
                }),
            threshold: self.threshold.to_string(),
            max_runs: self
                .max_runs
                .map(|runs| runs.to_string())
                .unwrap_or_default(),
        }
    }

    /// The options with what the form holds in place of what it asks for.
    /// An error comes with the row it is about.
    fn with_form(&self, values: &Values) -> Result<Self, (Field, String)> {
        let range = values.range.trim();
        if range.is_empty() {
            return Err((Field::Range, "Enter a revset".to_owned()));
        }
        let mut words = form::split_command(&values.command)
            .map_err(|message| (Field::Command, message))?
            .into_iter();
        let Some(command) = words.next() else {
            return Err((Field::Command, "Enter a command".to_owned()));
        };
        let rate = |field, choice, rate: &str| match choice {
            RateChoice::Learn => Ok(RateArg::Learn),
            RateChoice::Never => Ok(RateArg::Fixed(0.0)),
            RateChoice::Known => rate
                .parse()
                .map(RateArg::Fixed)
                .map_err(|_| (field, "Enter a number, e.g. 0.1".to_owned())),
        };
        let flake_rate = rate(Field::Flake, values.flake, &values.flake_rate)?;
        let miss_rate = rate(Field::Miss, values.miss, &values.miss_rate)?;
        // The form asks for no confidence where every result is taken at
        // its word.
        let bisect = values.flake == RateChoice::Never && values.miss == RateChoice::Never;
        let threshold = if bisect {
            1.0
        } else {
            values
                .threshold
                .parse()
                .map_err(|_| (Field::Threshold, "Enter a number, e.g. 0.99".to_owned()))?
        };
        let min_change = if miss_rate == RateArg::Learn && !values.min_change.is_empty() {
            Some(
                values
                    .min_change
                    .parse()
                    .map_err(|_| (Field::MinChange, "Enter a number, e.g. 0.2".to_owned()))?,
            )
        } else {
            None
        };
        let max_runs = if values.max_runs.is_empty() {
            None
        } else {
            Some(values.max_runs.parse().map_err(|_| {
                (
                    Field::MaxRuns,
                    "Enter a whole number above 0, or leave it empty for no limit".to_owned(),
                )
            })?)
        };
        let filled = Self {
            range: vec![RevisionArg::from(range.to_owned())],
            command: Some(command),
            args: words.collect(),
            flake_rate,
            miss_rate,
            min_change,
            bisect,
            max_runs,
            threshold,
            ..self.clone()
        };
        filled
            .validate()
            .map_err(|(field, err)| (field, err.error.to_string()))?;
        Ok(filled)
    }

    /// How the search is to read a run of the command.
    fn noise(&self) -> Noise {
        match (self.flake_rate, self.miss_rate) {
            (RateArg::Learn, RateArg::Learn) => Noise::learned(),
            (flake_rate, miss_rate) => Noise {
                fail_when_healthy: match flake_rate {
                    RateArg::Fixed(flake_rate) => Rate::Fixed(flake_rate),
                    RateArg::Learn => Rate::beta_mean(FLAKE_PRIOR_MEAN, FLAKE_PRIOR_STRENGTH),
                },
                fail_when_broken: match miss_rate {
                    RateArg::Fixed(miss_rate) => Rate::Fixed(1.0 - miss_rate),
                    RateArg::Learn => Noise::learned().fail_when_broken,
                },
            },
        }
    }

    fn command_line(&self) -> String {
        std::iter::once(self.program())
            .chain(self.args.iter().map(String::as_str))
            .collect::<Vec<_>>()
            .join(" ")
    }
}

// -------------------------------------------------------------------------------------------------

/// A rate as the command line gives it.
#[derive(Clone, Copy, Debug, PartialEq)]
enum RateArg {
    /// The hunt works the rate out from the runs.
    Learn,
    Fixed(f64),
}

impl FromStr for RateArg {
    type Err = String;

    fn from_str(value: &str) -> Result<Self, Self::Err> {
        if value == "learn" {
            return Ok(Self::Learn);
        }
        value
            .parse()
            .map(Self::Fixed)
            .map_err(|_| "expected a number such as 0.1, or `learn`".to_string())
    }
}

impl std::fmt::Display for RateArg {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Learn => write!(f, "learned"),
            Self::Fixed(rate) => write!(f, "{rate}"),
        }
    }
}

/// What the hunt takes the flake rate to be before any run, when none is
/// given and the miss rate is: around the mean, and held as firmly as this
/// many runs would make
/// it. A rate that is given and wrong costs answers. In simulated hunts over
/// 100 revisions at the default threshold, a fixed 1% named the right
/// revision in 82% of them when the test flaked on 20% of its runs, and in
/// 42% at 40%. This prior did so in at least 98% for every rate from 0 to
/// 40%, for up to four runs more than a hunt that is told the rate.
///
/// A hunt that learns both rates leans neither of them any way
/// ([`Noise::learned`]). In simulated hunts over 500 revisions, on a test
/// that flakes on 20% of its runs with a bug that shows on 60% of them, that
/// named the right revision in 98.7% of the hunts, as a hunt told both rates
/// did, for about twice the runs. Priors that lean did no better, and one
/// that expects the bug to show on 90% of the runs was wrong in 8%.
const FLAKE_PRIOR_MEAN: f64 = 0.1;
const FLAKE_PRIOR_STRENGTH: f64 = 4.0;

/// How likely it is, before any run, that nothing broke and the failure that
/// set off the hunt was a flake. The usual weight, that of one suspect,
/// shrinks as the range grows, until a couple of flakes at the newest
/// revision of a long range pass for a culprit. In simulated hunts on a test
/// that flakes on 20% of its runs, with nothing broken, that went wrong in
/// 5% of them. A quarter brought it under 1%, for about one run more when
/// there is a culprit.
const NO_CULPRIT_PRIOR: f64 = 0.25;

/// The default of `--threshold`, as the command line and the form write it.
const DEFAULT_THRESHOLD: &str = "0.99";

/// The default of `--min-change`: how far a revision has to move the share
/// of runs that fail for a hunt that learns the miss rate to keep looking
/// for it. Such a hunt cannot
/// settle on "no culprit" as it stands: a culprit that changes next to
/// nothing explains the same runs. It ends once it is sure that no revision
/// changes the share by this much.
///
/// A smaller margin finds rarer bugs and takes longer to give up. In
/// simulated hunts over 500 revisions with nothing to find, this one ended
/// after 27 runs on a command that never fails, 37 on one that flakes on 2%
/// of its runs, and 144 at 10%. Hunts with a culprit took as many runs and
/// were right as often as without it, down to a bug that moves the share by
/// 25 points (98.7%). At 19 points, one hunt in eleven took it for nothing.
const DEFAULT_MIN_CHANGE: f64 = 0.2;

/// A change in a rate as percentage points, for a report: 0.2 is 20, and
/// 0.125 is 12.5.
fn points(change: f64) -> f64 {
    (change * 10_000.0).round() / 100.0
}

/// How many of the likeliest answers a hunt that stops early lists.
const STANDING_LINES: usize = 5;

/// How a hunt ended, short of an error.
enum Ending {
    Concluded(Conclusion<usize>),
    /// No run could tell the search anything more, and it has no verdict.
    Exhausted,
    /// The command exited with status 127.
    Aborted,
    /// The user quit from the TUI.
    Cancelled,
    /// `--max-runs` came first.
    OutOfRuns,
}

// -------------------------------------------------------------------------------------------------

pub(crate) async fn run_cmd(
    ui: &mut Ui,
    command: &CommandHelper,
    args: RunArgs,
) -> Result<(), CommandError> {
    let args = args.settled();
    let missing = args.missing();
    match missing {
        None => args.validate().map_err(|(_, err)| err)?,
        // The form that asks for it needs a screen to draw on and keys to
        // read.
        Some(missing) if args.no_tui || !is_interactive() => {
            return Err(cli_error(format!("Missing {missing}")).hinted(
                "In a terminal, a form asks for missing arguments unless `--no-tui` is given.",
            ));
        }
        Some(_) => {}
    }

    let workspace_command = command.workspace_helper(ui).await?;

    // The revisions of the range as an ordered list of commits, oldest to
    // newest. A form has them already: it does not let go of a range that
    // comes to nothing.
    let (args, suspects, history, tui, asked) = if missing.is_some() {
        let Some(asked) = ask(ui, command, &workspace_command, args).await? else {
            writeln!(ui.status(), "Search canceled.")?;
            return Ok(());
        };
        (
            asked.args,
            asked.suspects,
            asked.history,
            Some(asked.tui),
            Some(asked.command_line),
        )
    } else {
        let (suspects, history) = resolve_suspects(ui, &workspace_command, &args.range).await?;
        (args, suspects, history, None, None)
    };

    let Some(start) = workspace_command.get_wc_commit().await? else {
        return Err(user_error(
            "This workspace has no working-copy commit to return to after the search",
        ));
    };
    let go_back = format!(
        "{} edit {}",
        command.app().get_name(),
        short_commit_hash(start.id())
    );

    // Initialize the search: one hypothesis per suspect, plus "no culprit"
    let mut search = Search::new(history, 0..suspects.slots(), args.noise());
    search.set_threshold(args.threshold);
    search.set_no_culprit_weight(
        suspects.slots() as f64 * NO_CULPRIT_PRIOR / (1.0 - NO_CULPRIT_PRIOR),
    );
    if let Some(min_change) = args.min_change() {
        search.set_min_change(min_change);
    }
    let mut hunt = Hunt {
        args: &args,
        suspects: &suspects,
        search,
        test: TestCommand::new(
            args.program(),
            &args.args,
            workspace_command.workspace_root(),
        ),
        checkout: None,
        iterations: 0,
        stale_runs: 0,
        log_dir: None,
        interrupt: Arc::new(Interrupt::new(go_back.clone())),
    };

    let mut display = Display::new(ui, &args, tui)?;
    display.started(&hunt)?;

    // A signal ends the process without coming back here.
    let interrupt = hunt.interrupt.clone();
    interrupt.set_tui(display.is_tui());
    let guard = CleanupGuard::new(move || interrupt.fire());

    let ending = hunt.search(workspace_command, command, &mut display).await;

    // Put the working copy back first, with the result, the error or the
    // user's wish to quit still in hand, so that none of them can skip it.
    let restored = if args.no_restore {
        Ok(true)
    } else {
        hunt.restore(command, &start).await
    };
    hunt.interrupt.disarm();
    drop(guard);

    let verdict = match &ending {
        Ok(Ending::Concluded(result)) => Some(hunt.verdict(result)),
        _ => None,
    };
    display.finish(&hunt, verdict.as_ref());

    let result = match ending {
        Err(err) => Err(err),
        // Not `?`: what is left to say about the working copy comes after.
        Ok(ending) => match command.workspace_helper_no_snapshot(ui).await {
            Ok(workspace_command) => hunt.report(ui, &workspace_command, &ending),
            Err(err) => Err(err),
        },
    };
    hunt.report_side_effects(ui)?;
    // The form is gone from the screen, and what it held with it.
    if let Some(command_line) = &asked {
        writeln!(ui.status(), "To run this search again:")?;
        writeln!(ui.status(), "  {command_line}")?;
    }

    match (args.no_restore, restored) {
        (true, _) => {
            if hunt.checkout.is_some() {
                writeln!(
                    ui.status(),
                    "The working copy is left at the last revision tested. To go back, run:"
                )?;
                writeln!(ui.status(), "  {go_back}")?;
            }
            result
        }
        (false, Ok(clean)) => {
            if hunt.checkout.is_some() {
                writeln!(ui.status(), "Working copy restored.")?;
            }
            if !clean {
                writeln!(
                    ui.warning_default(),
                    "The command left untracked files where the working copy has tracked \
                     ones. They now show up as changes."
                )?;
            }
            result
        }
        (false, Err(restore_err)) => {
            writeln!(
                ui.warning_default(),
                "Failed to restore the working copy: {}",
                restore_err.error
            )?;
            writeln!(ui.warning_default(), "To restore it manually, run:")?;
            writeln!(ui.warning_default(), "  {go_back}")?;
            // If the hunt failed too, that says more about what went wrong.
            result.and(Err(restore_err))
        }
    }
}

// -------------------------------------------------------------------------------------------------
// The form
// -------------------------------------------------------------------------------------------------

/// Whether there is a screen to draw on and keys to read.
fn is_interactive() -> bool {
    io::stdout().is_terminal() && io::stdin().is_terminal()
}

/// What a form that was sent off comes to.
struct Asked {
    args: RunArgs,
    suspects: Suspects,
    history: History,
    /// The screen the form was on, for the hunt to go on with.
    tui: HuntTui,
    /// The command that starts the same hunt without the form.
    command_line: String,
}

/// A range the form asked about, and what it came to: the suspects, or why
/// there are none.
struct LookedUp {
    range: String,
    found: Result<(Suspects, History), String>,
}

/// Asks on a form for what the command line left out. `None` when the user
/// calls it off.
async fn ask(
    ui: &Ui,
    command: &CommandHelper,
    workspace_command: &WorkspaceCommandHelper,
    args: RunArgs,
) -> Result<Option<Asked>, CommandError> {
    let mut tui = HuntTui::new()
        .map_err(|err| user_error_with_message("Failed to initialize the TUI for the form", err))?;
    // A signal ends the process without coming back here. Past the form,
    // the terminal is the hunt's to give back.
    let ours = Arc::new(AtomicBool::new(true));
    let _guard = CleanupGuard::new({
        let ours = ours.clone();
        move || {
            if ours.load(Ordering::SeqCst) {
                let _ = tui::leave();
            }
        }
    });
    tui.paste_in_one_piece(true);
    let asked = fill_in(ui, command, workspace_command, &args, &mut tui).await;
    tui.paste_in_one_piece(false);
    ours.store(false, Ordering::SeqCst);
    let Some((args, suspects, history, command_line)) = asked? else {
        tui.restore()?;
        return Ok(None);
    };
    Ok(Some(Asked {
        args,
        suspects,
        history,
        tui,
        command_line,
    }))
}

/// Shows the form and takes keys until it is sent off or called off.
async fn fill_in(
    ui: &Ui,
    command: &CommandHelper,
    workspace_command: &WorkspaceCommandHelper,
    args: &RunArgs,
    tui: &mut HuntTui,
) -> Result<Option<(RunArgs, Suspects, History, String)>, CommandError> {
    let mut form = Form::new(
        command.app().get_name(),
        args.to_form(),
        RunArgs::form_defaults(),
    );
    // What the range comes to is looked up when it changes, not at every
    // key. A range that came with the command line is looked up before the
    // first key.
    let mut looked_up: Option<LookedUp> = None;
    let mut action = Action::Left(Field::Range);
    loop {
        // Leaving the range and sending the form off both want to know
        // what the range comes to.
        if matches!(action, Action::Left(Field::Range) | Action::Submit) {
            let values = form.values();
            let range = values.range.trim();
            if !range.is_empty() {
                if looked_up.as_ref().is_none_or(|last| last.range != range) {
                    form.note_range(Ok("Resolving...".to_owned()));
                    tui.draw_form(&form)?;
                    let found = resolve_suspects(
                        ui,
                        workspace_command,
                        &[RevisionArg::from(range.to_owned())],
                    )
                    .await
                    .map_err(|err| explain(&err));
                    looked_up = Some(LookedUp {
                        range: range.to_owned(),
                        found,
                    });
                }
                if let Some(last) = &looked_up {
                    form.note_range(match &last.found {
                        Ok((suspects, _)) => Ok(match suspects.range.len() {
                            1 => "1 revision".to_owned(),
                            revisions => format!("{revisions} revisions"),
                        }),
                        Err(message) => Err(message.clone()),
                    });
                }
            }
            if action == Action::Submit {
                match (args.with_form(&values), looked_up.take()) {
                    (Err((field, message)), last) => {
                        form.fail(field, message);
                        looked_up = last;
                    }
                    (
                        Ok(filled),
                        Some(LookedUp {
                            found: Ok((suspects, history)),
                            ..
                        }),
                    ) => {
                        return Ok(Some((filled, suspects, history, form.command_line())));
                    }
                    (Ok(_), Some(last)) => {
                        if let Err(message) = &last.found {
                            form.fail(Field::Range, message.clone());
                        }
                        looked_up = Some(last);
                    }
                    // A form with no range is not one `with_form` accepts.
                    (Ok(_), None) => {}
                }
            }
        }

        tui.draw_form(&form)?;
        action = match tui.read_form_input()? {
            FormInput::Key(key) => form.on_key(key),
            FormInput::Paste(text) => {
                form.paste(&text);
                Action::None
            }
            FormInput::Redraw => Action::None,
        };
        if action == Action::Cancel {
            return Ok(None);
        }
    }
}

/// An error as the form shows it: what went wrong, why, and what may help.
fn explain(err: &CommandError) -> String {
    let mut text = err.error.to_string();
    let mut source = err.error.source();
    while let Some(cause) = source {
        text.push('\n');
        text.push_str(&cause.to_string());
        source = cause.source();
    }
    for hint in &err.hints {
        if let ErrorHint::PlainText(hint) = hint {
            text.push_str("\nHint: ");
            text.push_str(hint);
        }
    }
    text
}

// -------------------------------------------------------------------------------------------------
// The hunt
// -------------------------------------------------------------------------------------------------

struct Hunt<'a> {
    args: &'a RunArgs,
    suspects: &'a Suspects,
    search: Search<History>,
    test: TestCommand,
    /// Change ID of the working-copy commit the hunt made for the revision
    /// under test, once it has made one.
    checkout: Option<ChangeId>,
    /// Runs of the command so far, skips included.
    iterations: usize,
    /// Runs that began with files on disk the revision does not have.
    stale_runs: usize,
    /// Where the output of each run goes under the TUI.
    log_dir: Option<PathBuf>,
    interrupt: Arc<Interrupt>,
}

impl Hunt<'_> {
    async fn search(
        &mut self,
        mut workspace_command: WorkspaceCommandHelper,
        command: &CommandHelper,
        display: &mut Display<'_>,
    ) -> Result<Ending, CommandError> {
        // Use a null Ui for jj's own work to suppress its working copy messages
        let null_ui = Ui::null();

        loop {
            // Check for quit
            if display.poll_quit(self, None, Duration::ZERO) {
                return Ok(Ending::Cancelled);
            }

            if let Some(conclusion) = self.search.conclusion() {
                // Enough skips in a row add up to a conclusion of their own,
                // "one of all these", drawn from no result at all.
                if self.iterations > 0 && self.search.executions() == 0 {
                    return Err(user_error(format!(
                        "The command skipped every revision it ran on ({} runs, exit code 125), \
                         so the search has no results",
                        self.iterations
                    )));
                }
                return Ok(Ending::Concluded(conclusion));
            }

            if self
                .args
                .max_runs
                .is_some_and(|max_runs| self.iterations >= max_runs.get())
            {
                return Ok(Ending::OutOfRuns);
            }

            // The search asks for the run it expects to learn the most from.
            // That it has no verdict and nothing worth running is ruled out
            // by the rates it accepts, but is no reason to spin if it happens.
            let Some(slot) = self.search.next_probes(1, &[]).into_iter().next() else {
                return Ok(Ending::Exhausted);
            };
            let commit = self.suspects.commit(slot);

            display.testing(self, slot);

            let clean = self
                .check_out(&mut workspace_command, &null_ui, commit)
                .await?;
            let output = self.output_file(display, commit)?;
            let evaluation = self.evaluate(slot, commit, output, &mut |wait| {
                display.poll_quit(self, Some(slot), wait)
            })?;

            // Reload the workspace: the command may have run jj itself, and
            // the files it wrote belong in the commit it ran on, to leave
            // the working copy along with that commit.
            workspace_command = command.workspace_helper(&null_ui).await?;

            let outcome = match evaluation {
                Evaluation::Pass => {
                    self.search.record(slot, noisy_search::Outcome::Pass);
                    Outcome::Pass
                }
                Evaluation::Fail => {
                    self.search.record(slot, noisy_search::Outcome::Fail);
                    Outcome::Fail
                }
                // A revision that cannot be tested says nothing about where
                // the bug is. Counting it as a failure would blame it, or
                // something before it.
                Evaluation::Skip => {
                    self.search.mark_untestable(&slot);
                    Outcome::Skip
                }
                Evaluation::Abort => return Ok(Ending::Aborted),
                Evaluation::Cancelled => return Ok(Ending::Cancelled),
            };

            self.iterations += 1;
            if !clean {
                self.stale_runs += 1;
            }
            display.tested(self, slot, outcome, !clean)?;
        }
    }

    /// Makes `commit` the revision in the working copy. Returns whether the
    /// files on disk are then the ones it has.
    async fn check_out(
        &mut self,
        workspace_command: &mut WorkspaceCommandHelper,
        null_ui: &Ui,
        commit: &Commit,
    ) -> Result<bool, CommandError> {
        let mut tx = workspace_command.start_transaction();
        abandon_checkout(&mut tx, self.checkout.as_ref())?;
        let wc_commit = tx.check_out(commit)?;
        self.checkout = Some(wc_commit.change_id().clone());
        tx.finish(
            null_ui,
            format!(
                "Updated to revision {} for hunt",
                short_commit_hash(commit.id())
            ),
        )
        .await?;

        is_on_disk(workspace_command, null_ui, commit).await
    }

    /// Where the output of the next run goes: a file under the TUI, which
    /// has the screen, and nowhere special otherwise.
    fn output_file(
        &mut self,
        display: &Display,
        commit: &Commit,
    ) -> Result<Option<File>, CommandError> {
        if !display.is_tui() {
            return Ok(None);
        }
        let log_dir = match &self.log_dir {
            Some(log_dir) => log_dir,
            None => {
                let log_dir = tempfile::Builder::new()
                    .prefix("qq-hunt-")
                    .tempdir()
                    .map_err(|err| {
                        user_error_with_message(
                            "Failed to create a directory for the command's output",
                            err,
                        )
                    })?
                    .keep();
                self.log_dir.insert(log_dir)
            }
        };
        let path = log_dir.join(format!(
            "{:03}-{}.log",
            self.iterations + 1,
            short_commit_hash(commit.id())
        ));
        let file = File::create(&path).map_err(|err| {
            user_error_with_message(format!("Failed to create {}", path.display()), err)
        })?;
        Ok(Some(file))
    }

    /// Runs the command on the revision in the working copy. `quit` is asked,
    /// with how long it may take to answer, whether to give up on the run.
    fn evaluate(
        &self,
        slot: usize,
        commit: &Commit,
        output: Option<File>,
        quit: &mut dyn FnMut(Duration) -> bool,
    ) -> Result<Evaluation, CommandError> {
        let mut env = vec![
            ("JJ_HUNT_TARGET", commit.id().hex().into()),
            (
                "JJ_HUNT_POSITION",
                self.suspects.position(slot).to_string().into(),
            ),
        ];
        if let Ok(exe_path) = std::env::current_exe() {
            env.push(("JJ_EXECUTABLE_PATH", exe_path.into()));
        }

        self.test
            .run(&env, output, &self.interrupt, quit)
            .map_err(|err| {
                let not_found = err.kind() == io::ErrorKind::NotFound;
                let err = user_error_with_message(
                    format!(
                        "Failed to run evaluation command '{}' at revision {} ({})",
                        self.args.program(),
                        short_commit_hash(commit.id()),
                        self.suspects.label(slot),
                    ),
                    err,
                );
                if not_found {
                    err.hinted(
                        "The command runs in the workspace root with each revision checked out. \
                         A script in the workspace must exist in every revision tested.",
                    )
                } else {
                    err
                }
            })
    }

    /// Puts the working copy back on the commit it had before the hunt.
    ///
    /// Only this workspace's working copy moves. Restoring the whole
    /// repository to the operation the hunt began at would also take back
    /// whatever else happened in it since: a fetch, or a commit made from
    /// another workspace, during what can be a long run.
    ///
    /// Returns whether the files on disk are then the ones the commit has.
    async fn restore(&self, command: &CommandHelper, start: &Commit) -> Result<bool, CommandError> {
        if self.checkout.is_none() {
            return Ok(true);
        }

        let null_ui = Ui::null();
        let mut workspace_command = command.workspace_helper(&null_ui).await?;

        // The commit may have been rewritten while the hunt ran. Go to what
        // it is now. A commit with no visible version was an empty working
        // copy that jj dropped on the way out, and comes back as it was.
        let repo = workspace_command.repo().clone();
        let visible: Vec<_> = match repo.resolve_change_id(start.change_id()).await? {
            Some(targets) => targets
                .visible_with_offsets()
                .map(|(_, id)| id.clone())
                .collect(),
            None => vec![],
        };
        let target = match visible.as_slice() {
            [only] => repo.store().get_commit(only)?,
            _ => start.clone(),
        };

        let mut tx = workspace_command.start_transaction();
        abandon_checkout(&mut tx, self.checkout.as_ref())?;
        tx.edit(&target)?;
        tx.finish(&null_ui, "Restored working copy after hunt")
            .await?;
        is_on_disk(&mut workspace_command, &null_ui, &target).await
    }

    /// The name of the most likely answer so far, and its probability.
    /// There is none once the results contradict each other.
    fn leader(&self) -> Option<(String, f64)> {
        let (hypothesis, share) = self.search.best()?;
        Some(match hypothesis {
            Hypothesis::Culprit(slot) => (self.suspects.name(slot), share),
            // A hunt that learns the miss rate ends on how sure it is that
            // nothing changes, which "no culprit" is only a part of.
            Hypothesis::NoCulprit => (
                self.suspects.name(self.suspects.slots()),
                self.unchanged().unwrap_or(share),
            ),
        })
    }

    /// How sure a hunt that learns the miss rate is that no revision
    /// changes how often the command fails by enough to matter.
    fn unchanged(&self) -> Option<f64> {
        self.search.unchanged_probability(self.args.min_change()?)
    }

    /// The flake rate as the search has it: the one given, or what the runs
    /// so far make of it.
    fn flake_rate(&self) -> f64 {
        match self.args.flake_rate {
            RateArg::Fixed(flake_rate) => flake_rate,
            RateArg::Learn => self
                .search
                .estimated_rates()
                .map_or(FLAKE_PRIOR_MEAN, |(fail_when_healthy, _)| fail_when_healthy),
        }
    }

    /// The miss rate, likewise.
    fn miss_rate(&self) -> f64 {
        match self.args.miss_rate {
            RateArg::Fixed(miss_rate) => miss_rate,
            RateArg::Learn => self
                .search
                .estimated_rates()
                .map_or(0.5, |(_, fail_when_broken)| 1.0 - fail_when_broken),
        }
    }

    /// How the runs came out, as the answer `hypothesis` reads them.
    fn evidence(&self, hypothesis: &Hypothesis<usize>) -> String {
        let tally = self.search.tally(hypothesis);
        let with = tally.broken_fails + tally.broken_passes;
        let without = tally.healthy_fails + tally.healthy_passes;
        let mut parts = Vec::new();
        if with > 0 {
            parts.push(format!("{} of {with} runs with it", tally.broken_fails));
        }
        if without > 0 {
            let whose = match hypothesis {
                Hypothesis::Culprit(_) => " without it",
                Hypothesis::NoCulprit => "",
            };
            parts.push(format!("{} of {without} runs{whose}", tally.healthy_fails));
        }
        format!("failed {}", parts.join(", "))
    }

    /// The finished hunt in the few words the TUI has room for.
    fn verdict(&self, conclusion: &Conclusion<usize>) -> Verdict {
        match conclusion {
            Conclusion::Culprit {
                node: slot,
                confidence,
            } if self.suspects.is_base(*slot) => Verdict {
                tone: Tone::Unsure,
                headline: "ALREADY FAILING".to_string(),
                detail: format!(
                    "before the range at {}, {:.1}% confidence",
                    short_commit_hash(self.suspects.commit(*slot).id()),
                    confidence * 100.0
                ),
                culprit: None,
            },
            Conclusion::Culprit {
                node: slot,
                confidence,
            } => {
                let commit = self.suspects.commit(*slot);
                let author = commit.author();
                Verdict {
                    tone: Tone::Culprit,
                    headline: "FOUND CULPRIT".to_string(),
                    detail: format!(
                        "at position {} ({}), {:.1}% confidence",
                        self.suspects.position(*slot),
                        short_commit_hash(commit.id()),
                        confidence * 100.0
                    ),
                    culprit: Some(CulpritInfo {
                        commit_id: short_commit_hash(commit.id()),
                        change_id: short_change_hash(commit.change_id()),
                        description: commit.description().to_string(),
                        author_name: author.name.clone(),
                        author_email: author.email.clone(),
                    }),
                }
            }
            Conclusion::NoCulprit { confidence } => Verdict {
                tone: Tone::Clear,
                headline: "NO CULPRIT".to_string(),
                detail: match self.args.min_change() {
                    Some(min_change) => format!(
                        "({:.1}% confidence), no failure-rate change of {} points or more",
                        confidence * 100.0,
                        points(min_change)
                    ),
                    None => format!("({:.1}% confidence), likely a flake", confidence * 100.0),
                },
                culprit: None,
            },
            Conclusion::Ambiguous {
                candidates,
                confidence,
            } => Verdict {
                tone: Tone::Unsure,
                headline: "AMBIGUOUS".to_string(),
                detail: format!(
                    "between {} candidates ({:.1}% combined), listed on exit",
                    candidates.len(),
                    confidence * 100.0
                ),
                culprit: None,
            },
            Conclusion::Inconsistent => Verdict {
                tone: Tone::Unsure,
                headline: "INCONSISTENT RESULTS".to_string(),
                detail: "explained on exit".to_string(),
                culprit: None,
            },
        }
    }

    /// Prints how the hunt ended.
    fn report(
        &self,
        ui: &Ui,
        workspace_command: &WorkspaceCommandHelper,
        ending: &Ending,
    ) -> Result<(), CommandError> {
        let result = match ending {
            Ending::Concluded(conclusion) => self.report_verdict(ui, workspace_command, conclusion),
            stopped => self
                .report_standing(ui, workspace_command)
                .and(Err(match stopped {
                    Ending::Exhausted => user_error(
                        "The search ran out of revisions worth testing before it reached \
                         the threshold",
                    ),
                    Ending::Aborted => user_error("Search aborted by command (exit code 127)"),
                    Ending::OutOfRuns => user_error(format!(
                        "Search stopped at the limit of {} runs",
                        self.iterations
                    )),
                    _ => user_error("Search aborted by user"),
                })),
        };
        if matches!(ending, Ending::Concluded(_)) {
            writeln!(ui.status())?;
        }
        result
    }

    /// Prints where a hunt that stopped short of a verdict stood.
    fn report_standing(
        &self,
        ui: &Ui,
        workspace_command: &WorkspaceCommandHelper,
    ) -> Result<(), CommandError> {
        // Nothing has been learned before the first result.
        let answers = self.search.credible_set(0.9);
        if self.search.executions() == 0 || answers.is_empty() {
            return Ok(());
        }
        let mut formatter = ui.stdout_formatter();
        writeln!(formatter)?;
        writeln!(
            formatter,
            "Search stopped after {} iterations without a result. Most likely answers so far:",
            self.iterations
        )?;
        let shown = &answers[..answers.len().min(STANDING_LINES)];
        let width = shown
            .iter()
            .filter_map(|(hypothesis, _)| match hypothesis {
                Hypothesis::Culprit(slot) => Some(self.suspects.label(*slot).len()),
                Hypothesis::NoCulprit => None,
            })
            .max()
            .unwrap_or(0);
        for (hypothesis, share) in shown {
            let share = share * 100.0;
            match hypothesis {
                Hypothesis::Culprit(slot) => {
                    write!(formatter, "  {:>width$}  ", self.suspects.label(*slot))?;
                    workspace_command
                        .write_commit_summary(formatter.as_mut(), self.suspects.commit(*slot))?;
                    writeln!(formatter, "  ({share:.1}%)")?;
                }
                Hypothesis::NoCulprit => {
                    writeln!(formatter, "  no culprit  ({share:.1}%)")?;
                }
            }
        }
        if answers.len() > shown.len() {
            writeln!(formatter, "  and {} more", answers.len() - shown.len())?;
        }
        // What a hunt that learns the miss rate would have ended on, had
        // there been nothing to find.
        if let (Some(min_change), Some(unchanged)) = (self.args.min_change(), self.unchanged()) {
            writeln!(
                formatter,
                "  Probability that no revision changes the failure rate by {} points or \
                 more: {:.1}%",
                points(min_change),
                unchanged * 100.0
            )?;
        }
        writeln!(formatter)?;
        Ok(())
    }

    /// Prints what the hunt found.
    fn report_verdict(
        &self,
        ui: &Ui,
        workspace_command: &WorkspaceCommandHelper,
        conclusion: &Conclusion<usize>,
    ) -> Result<(), CommandError> {
        // Through the formatter, not the raw stream: a description or an
        // author name is whatever its commit says, escape sequences and all.
        let mut formatter = ui.stdout_formatter();
        writeln!(formatter)?;
        writeln!(
            formatter,
            "Search complete after {} iterations.",
            self.iterations
        )?;
        writeln!(formatter)?;

        let older_than_range = || {
            user_error("The culprit is older than the range")
                .hinted("Search a range that starts at a revision where the test passes.")
        };

        match conclusion {
            Conclusion::Culprit {
                node: slot,
                confidence,
            } if self.suspects.is_base(*slot) => {
                writeln!(
                    formatter,
                    "The test already fails before the range ({:.1}% confidence):",
                    confidence * 100.0
                )?;
                write!(formatter, "  ")?;
                workspace_command
                    .write_commit_summary(formatter.as_mut(), self.suspects.commit(*slot))?;
                writeln!(formatter)?;
                writeln!(
                    formatter,
                    "  Evidence: {}",
                    self.evidence(&Hypothesis::Culprit(*slot))
                )?;
                Err(older_than_range())
            }
            Conclusion::Culprit {
                node: slot,
                confidence,
            } => {
                let commit = self.suspects.commit(*slot);
                let author = commit.author();
                writeln!(
                    formatter,
                    "Found culprit at position {} ({:.1}% confidence):",
                    self.suspects.label(*slot),
                    confidence * 100.0,
                )?;
                writeln!(
                    formatter,
                    "  Change:  {}",
                    short_change_hash(commit.change_id())
                )?;
                writeln!(formatter, "  Commit:  {}", short_commit_hash(commit.id()))?;
                writeln!(formatter, "  Author:  {} <{}>", author.name, author.email)?;
                let first_line = commit
                    .description()
                    .lines()
                    .next()
                    .unwrap_or("(no description)");
                writeln!(formatter, "  Description: {}", first_line)?;
                writeln!(
                    formatter,
                    "  Evidence: {}",
                    self.evidence(&Hypothesis::Culprit(*slot))
                )?;
                Ok(())
            }
            Conclusion::NoCulprit { confidence } => {
                let min_change = self.args.min_change();
                if let Some(min_change) = min_change {
                    writeln!(
                        formatter,
                        "No culprit found ({:.1}% confidence). No revision in the range changes \
                         the failure rate by {} points or more.",
                        confidence * 100.0,
                        points(min_change)
                    )?;
                } else {
                    writeln!(
                        formatter,
                        "No culprit found ({:.1}% confidence). The original failure was likely \
                         a flake.",
                        confidence * 100.0
                    )?;
                }
                writeln!(
                    formatter,
                    "  Evidence: {}",
                    self.evidence(&Hypothesis::NoCulprit)
                )?;
                let tally = self.search.tally(&Hypothesis::NoCulprit);
                let runs = tally.healthy_fails + tally.healthy_passes;
                if let Some(min_change) = min_change {
                    if tally.healthy_fails as f64 >= min_change * runs as f64 {
                        // The runs cannot tell a test this flaky from a bug
                        // that every revision in the range already has.
                        writeln!(
                            formatter,
                            "  If those failures come from a bug, it is older than the range."
                        )?;
                    } else {
                        writeln!(
                            formatter,
                            "  A bug that changes the failure rate by less than {} points may \
                             still be in the range. Lower `--min-change` to look for one.",
                            points(min_change)
                        )?;
                    }
                } else if self.args.miss_rate == RateArg::Fixed(0.0) {
                    // One pass at the newest revision is all this takes, and
                    // a bug that hides gives one sooner or later.
                    writeln!(
                        formatter,
                        "  This assumes the bug fails every run. For an intermittent bug, \
                         rerun without {}.",
                        if self.args.bisect {
                            "`--bisect`"
                        } else {
                            "`--miss-rate`"
                        }
                    )?;
                }
                Ok(())
            }
            Conclusion::Ambiguous {
                candidates,
                confidence,
            } => {
                writeln!(
                    formatter,
                    "The culprit is one of these revisions ({:.1}% combined confidence). The \
                     command skipped some of them, so the search cannot tell them apart:",
                    confidence * 100.0
                )?;
                let slots = || {
                    candidates
                        .iter()
                        .filter_map(|(hypothesis, _)| match hypothesis {
                            Hypothesis::Culprit(slot) => Some(*slot),
                            Hypothesis::NoCulprit => None,
                        })
                };
                let width = slots()
                    .map(|slot| self.suspects.label(slot).len())
                    .max()
                    .unwrap_or(0);
                for (hypothesis, share) in candidates {
                    let share = share * 100.0;
                    let Hypothesis::Culprit(slot) = hypothesis else {
                        writeln!(formatter, "  no culprit  ({share:.1}%)")?;
                        continue;
                    };
                    write!(formatter, "  {:>width$}  ", self.suspects.label(*slot))?;
                    workspace_command
                        .write_commit_summary(formatter.as_mut(), self.suspects.commit(*slot))?;
                    write!(formatter, "  ({share:.1}%")?;
                    if self.suspects.is_base(*slot) {
                        write!(formatter, ", before the range")?;
                    }
                    if self.search.is_untestable(slot) {
                        write!(formatter, ", skipped")?;
                    }
                    writeln!(formatter, ")")?;
                }
                // Whichever of them it is, with nothing but bases to choose
                // from the answer lies before the range.
                if slots().count() == candidates.len()
                    && slots().all(|slot| self.suspects.is_base(slot))
                {
                    writeln!(formatter)?;
                    return Err(older_than_range());
                }
                Ok(())
            }
            Conclusion::Inconsistent => Err(user_error(
                "The results are inconsistent, and no single culprit explains all of them",
            )
            .hinted(
                "A flake rate of 0.0 treats every failure as proof of the bug, and a miss rate \
                 of 0.0 treats every pass as proof of its absence. Omit them to learn the rates.",
            )),
        }
    }

    /// Prints what the hunt left behind or could not vouch for.
    fn report_side_effects(&self, ui: &Ui) -> Result<(), CommandError> {
        if self.stale_runs > 0 {
            writeln!(
                ui.warning_default(),
                "In {} of {} runs the working copy did not match the revision under test, \
                 because files left by earlier runs were in the way. Those results may be wrong.",
                self.stale_runs,
                self.iterations
            )?;
        }
        if let Some(log_dir) = &self.log_dir {
            writeln!(
                ui.status(),
                "The output of each run is in {}",
                log_dir.display()
            )?;
        }
        Ok(())
    }
}

// -------------------------------------------------------------------------------------------------
// Output, plain (non-TUI) or interactive TUI
// -------------------------------------------------------------------------------------------------

enum Display<'a> {
    Plain {
        ui: &'a Ui,
    },
    Tui {
        tui: Box<HuntTui>,
        log: Vec<LogEntry>,
        command: String,
    },
}

impl<'a> Display<'a> {
    /// With `tui`, the hunt goes on where the form was. Without, it takes
    /// the screen if there is one.
    fn new(ui: &'a Ui, args: &RunArgs, tui: Option<HuntTui>) -> Result<Self, CommandError> {
        let tui = match tui {
            Some(tui) => tui,
            // The TUI needs a screen to draw on and keys to read.
            None if args.no_tui || !is_interactive() => return Ok(Self::Plain { ui }),
            None => match HuntTui::new() {
                Ok(tui) => tui,
                Err(err) => {
                    writeln!(
                        ui.warning_default(),
                        "Failed to initialize TUI ({err}), using plain output"
                    )?;
                    return Ok(Self::Plain { ui });
                }
            },
        };
        Ok(Self::Tui {
            tui: Box::new(tui),
            log: Vec::new(),
            command: args.command_line(),
        })
    }

    fn is_tui(&self) -> bool {
        matches!(self, Self::Tui { .. })
    }

    fn started(&mut self, hunt: &Hunt) -> Result<(), CommandError> {
        match self {
            Self::Plain { ui } => {
                writeln!(
                    ui.stdout(),
                    "Starting flake-aware search with {} suspects (flake_rate={}, miss_rate={}, \
                     threshold={}{})",
                    hunt.suspects.range.len(),
                    hunt.args.flake_rate,
                    hunt.args.miss_rate,
                    hunt.args.threshold,
                    hunt.args
                        .min_change()
                        .map(|min_change| format!(", min_change={min_change}"))
                        .unwrap_or_default()
                )?;
                writeln!(ui.stdout())?;
            }
            Self::Tui { .. } => self.draw(hunt, None, None),
        }
        Ok(())
    }

    /// A run is about to start.
    fn testing(&mut self, hunt: &Hunt, slot: usize) {
        self.draw(hunt, Some(slot), None);
    }

    /// A run has ended, and the search knows about it.
    fn tested(
        &mut self,
        hunt: &Hunt,
        slot: usize,
        outcome: Outcome,
        stale: bool,
    ) -> Result<(), CommandError> {
        let short_id = short_commit_hash(hunt.suspects.commit(slot).id());
        match self {
            Self::Plain { ui } => {
                let (leader, share) = hunt.leader().unwrap_or_else(|| ("-".to_string(), 0.0));
                writeln!(
                    ui.stdout(),
                    "#{}\t{}\t{}\t{}\t{:.1}%\t@{}",
                    hunt.iterations,
                    hunt.suspects.label(slot),
                    short_id,
                    outcome.as_str(),
                    share * 100.0,
                    leader,
                )?;
                // Said once here and summed up at the end: it tends to
                // repeat, and this is a table.
                if stale && hunt.stale_runs == 1 {
                    writeln!(
                        ui.warning_default(),
                        "The working copy at {} does not match that revision, so this result \
                         may be wrong",
                        hunt.suspects.label(slot)
                    )?;
                }
            }
            Self::Tui { log, .. } => {
                log.push(LogEntry {
                    iteration: hunt.iterations,
                    position: hunt.suspects.label(slot),
                    short_id,
                    outcome,
                    stale,
                });
                self.draw(hunt, Some(slot), None);
            }
        }
        Ok(())
    }

    /// Whether the user asked to quit, after waiting up to `wait` for it.
    /// `current` is the slot under test, for the redraw a resize calls for.
    fn poll_quit(&mut self, hunt: &Hunt, current: Option<usize>, wait: Duration) -> bool {
        let Self::Tui { tui, .. } = self else {
            // No keys to read. Ctrl-C is a signal here, and ends the
            // command along with the hunt.
            std::thread::sleep(wait);
            return false;
        };
        let Ok(input) = tui.poll(wait) else {
            return false;
        };
        if input.resized {
            self.draw(hunt, current, None);
        }
        input.quit
    }

    /// Shows the verdict, if there is one, until a key is pressed; then
    /// gives the terminal back for the report.
    fn finish(&mut self, hunt: &Hunt, verdict: Option<&Verdict>) {
        if verdict.is_some() {
            self.draw(hunt, None, verdict);
            while let Self::Tui { tui, .. } = self {
                match tui.poll(Duration::from_millis(250)) {
                    Ok(input) if input.any_key => break,
                    Ok(input) if input.resized => self.draw(hunt, None, verdict),
                    Ok(_) => {}
                    Err(_) => break,
                }
            }
        }
        if let Self::Tui { tui, .. } = self {
            hunt.interrupt.set_tui(false);
            tui.restore().ok();
        }
    }

    fn draw(&mut self, hunt: &Hunt, current: Option<usize>, verdict: Option<&Verdict>) {
        let Self::Tui { tui, log, command } = self else {
            return;
        };
        let log_dir = hunt.log_dir.as_ref().map(|dir| dir.display().to_string());
        let snap = HuntSnapshot {
            posterior: hunt.search.posterior().unwrap_or(&[]),
            leader: hunt.leader(),
            flake_rate: hunt.flake_rate(),
            flake_rate_learned: hunt.args.flake_rate == RateArg::Learn,
            miss_rate: hunt.miss_rate(),
            miss_rate_learned: hunt.args.miss_rate == RateArg::Learn,
            threshold: hunt.args.threshold,
            num_suspects: hunt.suspects.range.len(),
            current: current.map(|slot| {
                (
                    hunt.suspects.label(slot),
                    short_commit_hash(hunt.suspects.commit(slot).id()),
                )
            }),
            iterations: hunt.iterations,
            log,
            command,
            log_dir: log_dir.as_deref(),
            verdict,
        };
        // A frame that fails to draw is no reason to stop a hunt.
        let _ = tui.draw(&snap);
    }
}

// -------------------------------------------------------------------------------------------------
// Shared helpers
// -------------------------------------------------------------------------------------------------

/// Whether the working copy holds exactly the files of `commit`, which was
/// just checked out.
///
/// jj does not write a file where something untracked is in the way, such as
/// a build product that one revision ignores and another one tracks. It only
/// warns, and the warning went to the null Ui. A snapshot shows what is on
/// disk instead as a change.
async fn is_on_disk(
    workspace_command: &mut WorkspaceCommandHelper,
    null_ui: &Ui,
    commit: &Commit,
) -> Result<bool, CommandError> {
    workspace_command.maybe_snapshot(null_ui).await?;
    let on_disk = workspace_command.get_wc_commit().await?;
    Ok(on_disk.is_some_and(|wc_commit| wc_commit.tree_ids() == commit.tree_ids()))
}

/// Abandons the working-copy commit if it is the one the hunt made for the
/// revision it tested last.
///
/// jj does that itself for a commit that is still empty. This one holds
/// whatever files the command wrote, and would otherwise stay behind as a
/// visible revision for every run.
fn abandon_checkout(
    tx: &mut WorkspaceCommandTransaction,
    checkout: Option<&ChangeId>,
) -> Result<(), CommandError> {
    let workspace_name = tx.base_workspace_helper().workspace_name().to_owned();
    let repo = tx.repo();
    let view = repo.view();
    let Some(wc_commit_id) = view.get_wc_commit_id(&workspace_name) else {
        return Ok(());
    };
    let wc_commit = repo.store().get_commit(wc_commit_id)?;
    // The command moved the working copy. What it made is its own business.
    if Some(wc_commit.change_id()) != checkout {
        return Ok(());
    }
    let in_use = !view.heads().contains(wc_commit_id)
        || view
            .wc_commit_ids()
            .iter()
            .any(|(name, id)| *name != workspace_name && id == wc_commit_id)
        || any_ref_at(view.local_bookmarks(), wc_commit_id)
        || any_ref_at(view.local_tags(), wc_commit_id);
    if !in_use {
        tx.repo_mut().record_abandoned_commit(&wc_commit);
    }
    Ok(())
}

/// Whether any of the refs points at `commit_id`.
fn any_ref_at<'a, N>(
    mut refs: impl Iterator<Item = (N, &'a RefTarget)>,
    commit_id: &CommitId,
) -> bool {
    refs.any(|(_, target)| target.present_adds().any(|id| id == commit_id))
}
