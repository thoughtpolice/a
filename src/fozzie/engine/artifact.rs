// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

use crate::cli::{ReplayOptions, TargetOptions};
use crate::corpus::{digest, persist_new, persist_replace};
use crate::executor::{ExecutorConfig, Finding, FindingFingerprint, FindingKind};
use anyhow::{Context, Result, ensure};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde::{Deserialize, Serialize};
use std::ffi::OsString;
use std::fs;
use std::io::{BufReader, Read};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};

#[derive(Clone, Debug)]
pub struct ArtifactSink {
    directory: PathBuf,
    target: PathBuf,
    target_label: Option<String>,
    target_digest: String,
    target_args: Vec<OsString>,
    resources: Vec<(String, PathBuf)>,
    resource_digests: Vec<String>,
    cwd: Option<PathBuf>,
    timeout_ms: u64,
    max_input: usize,
    feature_capacity: usize,
    cmp_capacity: usize,
    campaign_seed: u64,
    sanitizer: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct RecordedFinding {
    pub kind: FindingKind,
    pub fingerprint: FindingFingerprint,
    pub confirmed: bool,
    pub input_digest: String,
    #[serde(with = "crate::path_serde")]
    pub input_path: PathBuf,
    #[serde(with = "crate::path_serde")]
    pub metadata_path: PathBuf,
    pub detail: String,
    pub repro: String,
    /// A `minimize` invocation over the recorded input.
    pub minimize: String,
}

#[derive(Serialize)]
struct FindingMetadata<'a> {
    schema_version: u32,
    fozzie_version: &'static str,
    instrumentation_schema: &'static str,
    kind: &'a FindingKind,
    fingerprint: &'a FindingFingerprint,
    confirmed: bool,
    detail: &'a str,
    input_digest: &'a str,
    input_size: usize,
    target: String,
    target_label: Option<&'a str>,
    target_digest: &'a str,
    target_args: Vec<String>,
    timeout_ms: u64,
    max_input: usize,
    feature_capacity: usize,
    cmp_capacity: usize,
    campaign_seed: u64,
    sanitizer: &'a str,
    execution: u64,
    stderr: String,
    repro: &'a str,
    minimize: &'a str,
    replay: ReplayManifest,
}

// Display strings in finding metadata may replace invalid UTF-8. These
// fields carry the original bytes and make large findings replayable without
// putting their entire input in a single command-line argument.
#[derive(Serialize, Deserialize)]
struct ReplayManifest {
    target_base64: String,
    target_args_base64: Vec<String>,
    #[serde(default)]
    resources_base64: Vec<(String, String)>,
    #[serde(default)]
    resource_digests: Vec<String>,
    #[serde(default)]
    cwd_base64: Option<String>,
    input_base64: String,
    timeout_ms: u64,
    max_input: usize,
    feature_capacity: usize,
    cmp_capacity: usize,
}

#[derive(Deserialize)]
struct ReplayDocument {
    schema_version: u32,
    fingerprint: FindingFingerprint,
    target_digest: String,
    input_digest: String,
    sanitizer: String,
    replay: ReplayManifest,
}

/// Decode inline replay bytes while rejecting an encoded payload larger than
/// the input limit can justify, before allocating the decoded buffer.
pub(crate) fn decode_replay_input(encoded: &str, max_input: usize) -> Result<Vec<u8>> {
    let max_encoded = max_input.div_ceil(3).saturating_mul(4);
    ensure!(
        encoded.len() <= max_encoded,
        "base64 input exceeds --max-input {max_input}"
    );
    let input = STANDARD.decode(encoded).context("decoding replay input")?;
    ensure!(
        input.len() <= max_input,
        "replay input exceeds --max-input {max_input}"
    );
    Ok(input)
}

pub fn replay_options(metadata: &Path) -> Result<ReplayOptions> {
    let file = fs::File::open(metadata)
        .with_context(|| format!("opening replay artifact {}", metadata.display()))?;
    let document: ReplayDocument =
        serde_json::from_reader(BufReader::new(file)).context("reading replay artifact")?;
    ensure!(
        document.schema_version == 3,
        "unsupported replay artifact schema"
    );
    let manifest = document.replay;
    let decode_os = |encoded: &str| -> Result<OsString> {
        Ok(OsString::from_vec(
            STANDARD
                .decode(encoded)
                .context("decoding replay argument")?,
        ))
    };
    let target = PathBuf::from(decode_os(&manifest.target_base64)?);
    ensure!(
        digest_file(&target)? == document.target_digest,
        "replay target digest has changed"
    );
    let input = decode_replay_input(&manifest.input_base64, manifest.max_input)?;
    ensure!(
        digest(&input) == document.input_digest,
        "replay input digest does not match artifact"
    );
    ensure!(
        manifest.resource_digests.len() == manifest.resources_base64.len(),
        "replay artifact has no resource digests"
    );
    for ((name, encoded), expected) in manifest
        .resources_base64
        .iter()
        .zip(&manifest.resource_digests)
    {
        let path = PathBuf::from(decode_os(encoded)?);
        ensure!(
            digest_file(&path)? == *expected,
            "replay resource {name} digest does not match artifact"
        );
    }
    Ok(ReplayOptions {
        target: TargetOptions {
            target,
            cwd: manifest
                .cwd_base64
                .as_deref()
                .map(decode_os)
                .transpose()?
                .map(PathBuf::from),
            target_args: manifest
                .target_args_base64
                .iter()
                .map(|argument| decode_os(argument))
                .collect::<Result<_>>()?,
            resources: manifest
                .resources_base64
                .iter()
                .map(|(name, path)| Ok((name.clone(), PathBuf::from(decode_os(path)?))))
                .collect::<Result<_>>()?,
            timeout_ms: manifest.timeout_ms,
            max_input: manifest.max_input,
            feature_capacity: manifest.feature_capacity,
            cmp_capacity: manifest.cmp_capacity,
            sanitizer: document.sanitizer,
            executor: crate::cli::ExecutorMode::Auto,
            startup_timeout_ms: 10_000,
            max_rss_mb: 0,
            malloc_fill_mb: 1024,
            leak_check: false,
        },
        input: None,
        base64: Some(manifest.input_base64),
        expect_finding: false,
        expect_kind: None,
        expect_code: None,
        expect_sanitizer: None,
        expected_fingerprint: Some(document.fingerprint),
    })
}

fn digest_file(path: &Path) -> Result<String> {
    let mut file = fs::File::open(path)
        .with_context(|| format!("opening target {} for hashing", path.display()))?;
    let mut hasher = blake3::Hasher::new();
    let mut buffer = [0_u8; 64 * 1024];
    loop {
        let amount = file
            .read(&mut buffer)
            .with_context(|| format!("hashing target {}", path.display()))?;
        if amount == 0 {
            break;
        }
        hasher.update(&buffer[..amount]);
    }
    Ok(hasher.finalize().to_hex().to_string())
}

impl ArtifactSink {
    pub fn new(
        workdir: &Path,
        config: &ExecutorConfig,
        target_label: Option<String>,
        campaign_seed: u64,
        sanitizer: String,
    ) -> Result<Self> {
        let directory = workdir.join("artifacts");
        fs::create_dir_all(&directory)
            .with_context(|| format!("creating artifact directory {}", directory.display()))?;
        let target_digest = digest_file(&config.target)?;
        let resource_digests = config
            .resources
            .iter()
            .map(|(name, path)| {
                digest_file(path)
                    .with_context(|| format!("hashing resource {name} at {}", path.display()))
            })
            .collect::<Result<Vec<_>>>()?;
        Ok(Self {
            directory,
            target: config.target.clone(),
            target_label,
            target_digest,
            target_args: config.target_args.clone(),
            resources: config.resources.clone(),
            resource_digests,
            cwd: config.cwd.clone().or_else(|| std::env::current_dir().ok()),
            timeout_ms: config.timeout.as_millis() as u64,
            max_input: config.max_input,
            feature_capacity: config.feature_capacity,
            cmp_capacity: config.cmp_capacity,
            campaign_seed,
            sanitizer,
        })
    }

    pub fn record(
        &self,
        input: &[u8],
        finding: &Finding,
        confirmed: bool,
        execution: u64,
    ) -> Result<RecordedFinding> {
        let input_digest = digest(input);
        let kind = kind_name(&finding.kind);
        let fingerprint_bytes =
            serde_json::to_vec(&finding.fingerprint).context("encoding finding fingerprint")?;
        let fingerprint_digest = digest(&fingerprint_bytes);
        let stem = format!("{kind}-{input_digest}-{}", &fingerprint_digest[..16]);
        let input_path = self.directory.join(&stem);
        let metadata_path = if confirmed {
            self.directory.join(format!("{stem}.confirmed.json"))
        } else {
            // Keep at most one pending record for a failure identity. A
            // confirmed record has a distinct, monotonic path, so concurrent
            // workers can refresh this diagnostic without downgrading it.
            self.directory.join(format!("{stem}.pending.json"))
        };
        persist_new(&input_path, input)?;

        let replay = ReplayManifest {
            target_base64: STANDARD.encode(self.target.as_os_str().as_bytes()),
            target_args_base64: self
                .target_args
                .iter()
                .map(|argument| STANDARD.encode(argument.as_bytes()))
                .collect(),
            resources_base64: self
                .resources
                .iter()
                .map(|(name, path)| (name.clone(), STANDARD.encode(path.as_os_str().as_bytes())))
                .collect(),
            resource_digests: self.resource_digests.clone(),
            cwd_base64: self
                .cwd
                .as_ref()
                .map(|cwd| STANDARD.encode(cwd.as_os_str().as_bytes())),
            input_base64: STANDARD.encode(input),
            timeout_ms: self.timeout_ms,
            max_input: self.max_input,
            feature_capacity: self.feature_capacity,
            cmp_capacity: self.cmp_capacity,
        };
        let repro = self
            .reproduction_command(&replay.input_base64)
            .unwrap_or_else(|| {
                format!(
                    "buck2 run root//src/fozzie/engine:fozzie -- replay-artifact {}",
                    shell_word(&metadata_path)
                )
            });
        let minimize = self.minimize_command(&input_path, &metadata_path);
        let metadata = FindingMetadata {
            schema_version: 3,
            fozzie_version: option_env!("DEPOT_VERSION").unwrap_or("development"),
            instrumentation_schema: "fozzie-sancov-v1",
            kind: &finding.kind,
            fingerprint: &finding.fingerprint,
            confirmed,
            detail: &finding.detail,
            input_digest: &input_digest,
            input_size: input.len(),
            target: self.target.to_string_lossy().into_owned(),
            target_label: self.target_label.as_deref(),
            target_digest: &self.target_digest,
            target_args: self
                .target_args
                .iter()
                .map(|argument| argument.to_string_lossy().into_owned())
                .collect(),
            timeout_ms: self.timeout_ms,
            max_input: self.max_input,
            feature_capacity: self.feature_capacity,
            cmp_capacity: self.cmp_capacity,
            campaign_seed: self.campaign_seed,
            sanitizer: &self.sanitizer,
            execution,
            stderr: String::from_utf8_lossy(&finding.stderr).into_owned(),
            repro: &repro,
            minimize: &minimize,
            replay,
        };
        let mut bytes =
            serde_json::to_vec_pretty(&metadata).context("encoding finding metadata")?;
        bytes.push(b'\n');
        persist_replace(&metadata_path, &bytes)?;

        Ok(RecordedFinding {
            kind: finding.kind.clone(),
            fingerprint: finding.fingerprint.clone(),
            confirmed,
            input_digest,
            input_path,
            metadata_path,
            detail: finding.detail.clone(),
            repro,
            minimize,
        })
    }

    /// The options every invocation of the target shares: the executable,
    /// its arguments and resources, and the executor limits. Only UTF-8
    /// values can be passed through the ordinary CLI.
    fn target_options(&self) -> Option<String> {
        let mut options = format!("--target {}", shell_quote(self.target.to_str()?));
        for argument in &self.target_args {
            options.push_str(" --target-arg ");
            options.push_str(&shell_quote(argument.to_str()?));
        }
        for (name, path) in &self.resources {
            options.push_str(" --resource ");
            options.push_str(&shell_quote(&format!("{name}={}", path.to_str()?)));
        }
        options.push_str(&format!(
            " --timeout-ms {} --max-input {} --feature-capacity {} --cmp-capacity {}",
            self.timeout_ms, self.max_input, self.feature_capacity, self.cmp_capacity,
        ));
        Some(options)
    }

    fn minimize_command(&self, input_path: &Path, metadata_path: &Path) -> String {
        match (self.target_options(), input_path.to_str()) {
            (Some(options), Some(input)) => format!(
                "buck2 run root//src/fozzie/engine:fozzie -- minimize {options} --input {}",
                shell_quote(input)
            ),
            _ => format!(
                "buck2 run root//src/fozzie/engine:fozzie -- minimize-artifact {}",
                shell_word(metadata_path)
            ),
        }
    }

    fn reproduction_command(&self, encoded: &str) -> Option<String> {
        const MAX_INLINE_COMMAND_BYTES: usize = 32 * 1024;
        if encoded.len() > MAX_INLINE_COMMAND_BYTES {
            return None;
        }
        let mut command = format!(
            "buck2 run root//src/fozzie/engine:fozzie -- replay --target {}",
            shell_quote(self.target.to_str()?)
        );
        for argument in &self.target_args {
            command.push_str(" --target-arg ");
            command.push_str(&shell_quote(argument.to_str()?));
            if command.len() > MAX_INLINE_COMMAND_BYTES {
                return None;
            }
        }
        for (name, path) in &self.resources {
            command.push_str(" --resource ");
            command.push_str(&shell_quote(&format!("{name}={}", path.to_str()?)));
        }
        command.push_str(&format!(
            " --timeout-ms {} --max-input {} --feature-capacity {} --cmp-capacity {} --base64 {}",
            self.timeout_ms,
            self.max_input,
            self.feature_capacity,
            self.cmp_capacity,
            shell_quote(encoded),
        ));
        (command.len() <= MAX_INLINE_COMMAND_BYTES).then_some(command)
    }
}

fn kind_name(kind: &FindingKind) -> &'static str {
    match kind {
        FindingKind::Crash => "crash",
        FindingKind::Hang => "hang",
        FindingKind::MemoryLimit => "memory_limit",
        FindingKind::NonzeroHarness => "nonzero",
        FindingKind::Exit => "exit",
    }
}

fn shell_word(path: &Path) -> String {
    match path.to_str() {
        Some(value) => shell_quote(value),
        None => shell_quote_bytes(path.as_os_str().as_bytes()),
    }
}

fn shell_quote(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\\''"))
}

/// ANSI-C quoting keeps arbitrary Unix bytes out of the command text while
/// letting a shell reconstruct them as one argument.
fn shell_quote_bytes(bytes: &[u8]) -> String {
    let mut quoted = String::from("$'");
    for &byte in bytes {
        match byte {
            b'\'' => quoted.push_str("\\'"),
            b'\\' => quoted.push_str("\\\\"),
            b'\n' => quoted.push_str("\\n"),
            b'\r' => quoted.push_str("\\r"),
            b'\t' => quoted.push_str("\\t"),
            0x20..=0x7e => quoted.push(byte as char),
            _ => quoted.push_str(&format!("\\x{byte:02x}")),
        }
    }
    quoted.push('\'');
    quoted
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::OsString;
    use std::time::Duration;

    #[test]
    fn quotes_reproduction_arguments() {
        assert_eq!(shell_quote("a'b"), "'a'\\''b'");
    }

    #[test]
    fn shell_word_preserves_non_utf8_bytes() {
        let path = PathBuf::from(OsString::from_vec(b"/tmp/a\xff'b".to_vec()));
        assert_eq!(shell_word(&path), "$'/tmp/a\\xff\\'b'");
    }

    #[test]
    fn base64_input_is_bounded_before_decoding() {
        assert_eq!(decode_replay_input("YWJj", 3).unwrap(), b"abc");
        assert!(decode_replay_input("YWJjZA==", 3).is_err());
        assert!(decode_replay_input(&"A".repeat(1024), 3).is_err());
    }

    #[test]
    fn non_utf8_arguments_use_metadata_commands() {
        let directory = tempfile::tempdir().unwrap();
        let target = directory.path().join("target");
        fs::write(&target, b"binary").unwrap();
        let config = ExecutorConfig {
            target,
            target_args: vec![OsString::from_vec(vec![b'-', 0xff])],
            executor: crate::cli::ExecutorMode::Auto,
            cwd: None,
            resources: Vec::new(),
            max_input: 4096,
            timeout: Duration::from_millis(77),
            feature_capacity: 123,
            cmp_capacity: 45,
            sanitizer: "none".to_owned(),
            startup_timeout: Duration::from_secs(10),
            max_rss_mb: 0,
            max_rss_bytes: 0,
            malloc_fill_bytes: 1024 * 1024,
            leak_check: false,
        };
        let sink = ArtifactSink::new(directory.path(), &config, None, 7, "none".into()).unwrap();
        let finding = Finding {
            kind: FindingKind::NonzeroHarness,
            fingerprint: FindingFingerprint {
                kind: FindingKind::NonzeroHarness,
                code: Some(17),
                sanitizer: None,
                stack: None,
            },
            detail: "returned 17".into(),
            stderr: Vec::new(),
        };
        let recorded = sink.record(b"bad", &finding, true, 1).unwrap();
        assert!(recorded.minimize.contains("minimize-artifact"));
        assert!(recorded.repro.contains("replay-artifact"));
        assert!(!recorded.minimize.contains('\u{fffd}'));
        assert!(!recorded.repro.contains('\u{fffd}'));
    }

    #[test]
    fn records_input_and_machine_readable_metadata() {
        let directory = tempfile::tempdir().unwrap();
        let target = directory.path().join("target");
        fs::write(&target, b"binary").unwrap();
        fs::write(directory.path().join("oracle.txt"), b"ok\n").unwrap();
        let config = ExecutorConfig {
            target,
            target_args: vec![OsString::from("--mode=a b")],
            executor: crate::cli::ExecutorMode::Auto,
            cwd: None,
            resources: vec![("oracle".to_owned(), directory.path().join("oracle.txt"))],
            max_input: 4096,
            timeout: Duration::from_millis(77),
            feature_capacity: 123,
            cmp_capacity: 45,
            sanitizer: "none".to_owned(),
            startup_timeout: Duration::from_secs(10),
            max_rss_mb: 0,
            max_rss_bytes: 0,
            malloc_fill_bytes: 1024 * 1024,
            leak_check: false,
        };
        let sink = ArtifactSink::new(
            directory.path(),
            &config,
            Some("//demo:fuzz".into()),
            7,
            "address".into(),
        )
        .unwrap();
        let finding = Finding {
            kind: FindingKind::Crash,
            fingerprint: FindingFingerprint {
                kind: FindingKind::Crash,
                code: Some(6),
                sanitizer: Some("address:heap-buffer-overflow".into()),
                stack: None,
            },
            detail: "signal 6".into(),
            stderr: b"backtrace".to_vec(),
        };
        let recorded = sink.record(b"bad", &finding, true, 9).unwrap();
        assert_eq!(fs::read(&recorded.input_path).unwrap(), b"bad");
        let metadata: serde_json::Value =
            serde_json::from_slice(&fs::read(&recorded.metadata_path).unwrap()).unwrap();
        assert_eq!(metadata["confirmed"], true);
        assert_eq!(metadata["target_label"], "//demo:fuzz");
        assert_eq!(metadata["sanitizer"], "address");
        assert_eq!(metadata["fingerprint"]["code"], 6);
        assert_eq!(
            metadata["fingerprint"]["sanitizer"],
            "address:heap-buffer-overflow"
        );
        assert_eq!(metadata["schema_version"], 3);
        assert_eq!(metadata["target_args"][0], "--mode=a b");
        assert_eq!(metadata["timeout_ms"], 77);
        assert_eq!(metadata["max_input"], 4096);
        assert!(
            recorded
                .repro
                .starts_with("buck2 run root//src/fozzie/engine:fozzie -- replay")
        );
        assert!(recorded.repro.contains("--target-arg '--mode=a b'"));
        assert!(recorded.repro.contains("--timeout-ms 77"));
        assert!(recorded.repro.contains("--base64 'YmFk'"));
        let replay = replay_options(&recorded.metadata_path).unwrap();
        assert_eq!(replay.target.target_args, config.target_args);
        assert_eq!(replay.target.resources, config.resources);
        assert!(
            recorded.repro.contains("--resource 'oracle="),
            "{}",
            recorded.repro
        );
        assert!(
            recorded
                .minimize
                .starts_with("buck2 run root//src/fozzie/engine:fozzie -- minimize --target ")
                && recorded.minimize.contains("--resource 'oracle=")
                && recorded
                    .minimize
                    .ends_with(&format!(" --input {}", shell_word(&recorded.input_path))),
            "{}",
            recorded.minimize
        );
        assert_eq!(metadata["minimize"], recorded.minimize);
        assert_eq!(replay.target.target, config.target);
        assert_eq!(replay.base64.as_deref(), Some("YmFk"));
        assert_eq!(replay.target.cwd, std::env::current_dir().ok());
        assert_eq!(
            replay.expected_fingerprint,
            Some(finding.fingerprint.clone())
        );

        fs::write(directory.path().join("oracle.txt"), b"changed\n").unwrap();
        assert!(replay_options(&recorded.metadata_path).is_err());
        fs::write(directory.path().join("oracle.txt"), b"ok\n").unwrap();

        let pending = sink.record(b"bad", &finding, false, 10).unwrap();
        assert_ne!(recorded.metadata_path, pending.metadata_path);
        let confirmed_metadata: serde_json::Value =
            serde_json::from_slice(&fs::read(&recorded.metadata_path).unwrap()).unwrap();
        assert_eq!(confirmed_metadata["confirmed"], true);
        let pending_metadata: serde_json::Value =
            serde_json::from_slice(&fs::read(&pending.metadata_path).unwrap()).unwrap();
        assert_eq!(pending_metadata["confirmed"], false);

        let refreshed = sink.record(b"bad", &finding, false, 11).unwrap();
        assert_eq!(pending.metadata_path, refreshed.metadata_path);
        let refreshed_metadata: serde_json::Value =
            serde_json::from_slice(&fs::read(&refreshed.metadata_path).unwrap()).unwrap();
        assert_eq!(refreshed_metadata["execution"], 11);

        let mut corrupted = metadata.clone();
        corrupted["replay"]["input_base64"] = "YWJj".into();
        fs::write(
            &recorded.metadata_path,
            serde_json::to_vec(&corrupted).unwrap(),
        )
        .unwrap();
        assert!(
            replay_options(&recorded.metadata_path)
                .unwrap_err()
                .to_string()
                .contains("input digest")
        );
        fs::write(
            &recorded.metadata_path,
            serde_json::to_vec(&metadata).unwrap(),
        )
        .unwrap();
        fs::write(&config.target, b"different binary").unwrap();
        assert!(
            replay_options(&recorded.metadata_path)
                .unwrap_err()
                .to_string()
                .contains("target digest")
        );
    }
}
