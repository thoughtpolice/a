// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

use crate::executor::FindingFingerprint;
use crate::mutate::Strategy;
use clap::{Args, Parser, Subcommand};
use std::ffi::OsString;
use std::path::PathBuf;

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, clap::ValueEnum)]
pub enum ExecutorMode {
    /// Keep one target process until instability is observed, then use a
    /// fresh process for each input.
    #[default]
    Auto,
    /// Keep one target process for the whole worker lifetime.
    Persistent,
    /// Start a fresh target process for every input.
    Fresh,
}

#[derive(Debug, Parser)]
#[command(name = "fozzie", about = "Buck-native compiled-code fuzzer")]
pub struct Cli {
    #[command(subcommand)]
    pub command: Command,
}

#[derive(Debug, Subcommand)]
pub enum Command {
    /// Replay the seed corpus and perform a coverage-guided fuzzing campaign.
    Fuzz(FuzzOptions),
    /// Execute one input and report whether the target fails.
    Replay(ReplayOptions),
    /// Replay saved finding metadata, preserving argument bytes and checking digests.
    ReplayArtifact {
        /// Finding metadata JSON file.
        metadata: PathBuf,
    },
    /// Reduce a failing input while preserving its structured failure fingerprint.
    Minimize(MinimizeOptions),
    /// Reduce the input named by saved finding metadata, preserving argument bytes.
    MinimizeArtifact(MinimizeArtifactOptions),
    /// Watch running and finished fuzzing campaigns.
    Tui(TuiOptions),
}

/// The options a Buck rule pins may be given again on the command line;
/// the last occurrence wins.
#[derive(Clone, Debug, Args)]
pub struct TargetOptions {
    /// Instrumented persistent target executable.
    #[arg(long, overrides_with = "target")]
    pub target: PathBuf,

    /// Working directory for the target process.
    #[arg(long, overrides_with = "cwd")]
    pub cwd: Option<PathBuf>,

    /// Argument forwarded to the target before its persistent loop starts.
    #[arg(long = "target-arg", allow_hyphen_values = true)]
    pub target_args: Vec<OsString>,

    /// A file the target may ask for by name. The target receives
    /// `--fozzie-resource=NAME=PATH` with the path made absolute.
    #[arg(long = "resource", value_name = "NAME=PATH", value_parser = parse_resource)]
    pub resources: Vec<(String, PathBuf)>,

    /// Maximum bytes in one fuzz input.
    #[arg(long, default_value_t = 65_536, overrides_with = "max_input")]
    pub max_input: usize,

    /// Parent-enforced timeout for one harness call.
    #[arg(long, default_value_t = 1_000, overrides_with = "timeout_ms")]
    pub timeout_ms: u64,

    /// Maximum sparse coverage features returned by one run.
    #[arg(long, default_value_t = 65_536, overrides_with = "feature_capacity")]
    pub feature_capacity: usize,

    /// Maximum comparison observations returned by one run.
    #[arg(long, default_value_t = 4_096, overrides_with = "cmp_capacity")]
    pub cmp_capacity: usize,

    /// Instrumentation/sanitizer profile of the target, recorded in finding metadata.
    #[arg(
        long,
        default_value = "none",
        value_parser = ["none", "address"],
        overrides_with = "sanitizer"
    )]
    pub sanitizer: String,

    /// Target process reuse strategy: auto, persistent, or fresh per input.
    #[arg(long, value_enum, default_value_t = ExecutorMode::Auto, overrides_with = "executor")]
    pub executor: ExecutorMode,

    /// Milliseconds allowed for a target to connect and send Hello.
    #[arg(long, default_value_t = 10_000, overrides_with = "startup_timeout_ms")]
    pub startup_timeout_ms: u64,

    /// Maximum resident memory per target process in MiB; zero disables the limit.
    #[arg(long, default_value_t = 0, overrides_with = "max_rss_mb")]
    pub max_rss_mb: u64,

    /// Size of each freshly allocated heap fill in MiB (ASan profiles).
    #[arg(long, default_value_t = 1024, overrides_with = "malloc_fill_mb")]
    pub malloc_fill_mb: u64,

    /// Run leak checking in fresh processes (requires the address profile).
    #[arg(long)]
    pub leak_check: bool,
}

#[derive(Debug, Args)]
pub struct FuzzOptions {
    #[command(flatten)]
    pub target: TargetOptions,

    /// A seed file or directory. May be repeated.
    #[arg(long = "corpus")]
    pub corpus: Vec<PathBuf>,

    /// A libFuzzer-style dictionary file. May be repeated.
    #[arg(long = "dictionary")]
    pub dictionaries: Vec<PathBuf>,

    /// Durable campaign directory. A temporary directory is retained on findings when omitted.
    #[arg(long)]
    pub workdir: Option<PathBuf>,

    /// Campaign execution budget in seconds after setup; zero means no time limit.
    #[arg(long, default_value_t = 10, overrides_with = "duration")]
    pub duration: u64,

    /// Maximum primary campaign executions; verification runs are extra and reported separately.
    #[arg(long, default_value_t = 0, overrides_with = "runs")]
    pub runs: u64,

    /// Persistent target processes; zero selects available parallelism.
    #[arg(long, default_value_t = 0, overrides_with = "jobs")]
    pub jobs: usize,

    /// Which mutation engines to use: Fozzie's byte mutators, kermit's
    /// structure-guessing ones, or both, picked at random for each input.
    #[arg(long, value_enum, default_value_t = Strategy::Both, overrides_with = "mutator")]
    pub mutator: Strategy,

    /// Kermit's mutators and their priorities, in radamsa's syntax, as in
    /// num=5,ld,bd=0.
    #[arg(long, default_value = kermit::DEFAULT_MUTATORS, overrides_with = "kermit_mutations")]
    pub kermit_mutations: String,

    /// Kermit's mutation patterns and their priorities.
    #[arg(long, default_value = kermit::DEFAULT_PATTERNS, overrides_with = "kermit_patterns")]
    pub kermit_patterns: String,

    /// Reproducible campaign RNG seed.
    #[arg(long, default_value_t = 0xF022_1E_u64, overrides_with = "seed")]
    pub seed: u64,

    /// Observations per input used to classify coverage stability (1-10).
    #[arg(long, default_value_t = 2, overrides_with = "stability_runs")]
    pub stability_runs: u32,

    /// Buck label recorded in finding metadata.
    #[arg(long, overrides_with = "target_label")]
    pub target_label: Option<String>,

    /// Use deterministic one-worker test defaults.
    #[arg(long)]
    pub test_mode: bool,

    /// Continue fuzzing after a confirmed finding instead of stopping.
    #[arg(long)]
    pub keep_going: bool,

    /// Succeed only if the campaign confirms a finding.
    #[arg(long)]
    pub expect_finding: bool,
}

#[derive(Debug, Args)]
pub struct ReplayOptions {
    #[command(flatten)]
    pub target: TargetOptions,

    /// Input file to replay.
    #[arg(long, conflicts_with = "base64")]
    pub input: Option<PathBuf>,

    /// Inline base64 input, useful when a Buck test sandbox has disappeared.
    #[arg(long, conflicts_with = "input")]
    pub base64: Option<String>,

    /// Succeed only if replay produces a finding (useful for regression tests).
    #[arg(long)]
    pub expect_finding: bool,

    /// Require this finding kind when --expect-finding is set.
    #[arg(
        long,
        requires = "expect_finding",
        value_parser = ["crash", "hang", "memory_limit", "nonzero_harness", "exit"]
    )]
    pub expect_kind: Option<String>,

    /// Require this signal, exit status, or harness result when --expect-finding is set.
    #[arg(long, requires = "expect_finding", allow_hyphen_values = true)]
    pub expect_code: Option<i32>,

    /// Require a finding reported by this sanitizer when --expect-finding is set.
    #[arg(
        long,
        requires = "expect_finding",
        value_parser = ["address", "memory", "thread", "undefined-behavior", "leak"]
    )]
    pub expect_sanitizer: Option<String>,

    /// Saved finding identity from replay-artifact metadata.
    #[arg(skip)]
    pub expected_fingerprint: Option<FindingFingerprint>,
}

#[derive(Debug, Args)]
pub struct MinimizeOptions {
    #[command(flatten)]
    pub target: TargetOptions,

    /// Failing input to reduce.
    #[arg(long)]
    pub input: PathBuf,

    /// Destination; defaults to INPUT.minimized.
    #[arg(long)]
    pub output: Option<PathBuf>,

    /// Only delete byte ranges. By default minimization also deletes whole
    /// lines and bracketed nodes, lowers numbers and simplifies bytes.
    #[arg(long)]
    pub bytes_only: bool,
}

#[derive(Debug, Args)]
pub struct MinimizeArtifactOptions {
    /// Finding metadata JSON file.
    #[arg(long)]
    pub metadata: PathBuf,

    /// Destination; defaults to METADATA.minimized.
    #[arg(long)]
    pub output: Option<PathBuf>,

    /// Only delete byte ranges.
    #[arg(long)]
    pub bytes_only: bool,
}

#[derive(Debug, Args)]
pub struct TuiOptions {
    /// A campaign directory to watch in addition to the registered ones. May be repeated.
    #[arg(long = "workdir")]
    pub workdirs: Vec<PathBuf>,

    /// Ignore the campaign registry and watch only the --workdir directories.
    #[arg(long)]
    pub no_registry: bool,

    /// Render one frame as plain text to stdout and exit, without raw mode.
    #[arg(long)]
    pub once: bool,

    /// Milliseconds between status refreshes.
    #[arg(long, default_value_t = 1000)]
    pub refresh_ms: u64,

    /// Frame width for --once; defaults to the terminal width or 120.
    #[arg(long, requires = "once")]
    pub width: Option<u16>,

    /// Frame height for --once; defaults to the terminal height or 40.
    #[arg(long, requires = "once")]
    pub height: Option<u16>,
}

fn parse_resource(text: &str) -> Result<(String, PathBuf), String> {
    match text.split_once('=') {
        Some((name, path)) if !name.is_empty() && !path.is_empty() => {
            Ok((name.to_owned(), PathBuf::from(path)))
        }
        _ => Err(format!("expected NAME=PATH, got {text:?}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pinned_target_options_allow_last_occurrence_to_win() {
        let cli = Cli::try_parse_from([
            "fozzie",
            "fuzz",
            "--target",
            "first",
            "--target",
            "second",
            "--target-label",
            "first-label",
            "--target-label",
            "second-label",
        ])
        .unwrap();
        let Command::Fuzz(options) = cli.command else {
            panic!("expected fuzz command");
        };
        assert_eq!(options.target.target, PathBuf::from("second"));
        assert_eq!(options.target_label.as_deref(), Some("second-label"));
    }
}
