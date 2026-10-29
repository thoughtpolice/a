// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: MPL-2.0
//
// Adapted from rust-query-crlite in https://github.com/mozilla/crlite, by the
// Mozilla Foundation and contributors, under the same license.

//! `revcheck`: check certificates against Firefox's revocation data, as
//! Firefox does: OneCRL for every certificate in a chain, so that a revoked
//! intermediate is caught, then CRLite for the leaf. Derived from upstream's
//! `rust-query-crlite`, with TLS and downloads through BoringSSL.

use std::fmt;
use std::io::{IsTerminal, Write};
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::{Duration, SystemTime};

use clap::Parser;
use crlite::{Channel, Database, Instance, Status};
use log::{LevelFilter, debug, warn};
use onecrl::OneCrl;
use openssl::nid::Nid;
use openssl::ssl::{SslConnector, SslMethod, SslVerifyMode};
use openssl::x509::X509;
use revocation::ONECRL_FILE;

#[global_allocator]
static GLOBAL_ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);

/// Data older than this draws a warning: Remote Settings publishes new
/// CRLite filters several times a day.
const STALE_AFTER: Duration = Duration::from_secs(2 * 24 * 60 * 60);

/// Check certificates against Firefox's revocation data (OneCRL and CRLite).
///
/// Each certificate or chain checked gets a line on stdout: `ok`, `revoked`
/// or `error`, its name, and why. The exit status is 1 if anything is
/// revoked, otherwise 2 if anything could not be checked, otherwise 0. Like
/// Firefox's checks, these are soft: `ok` includes a certificate whose
/// issuer is not enrolled in CRLite or that the filters do not cover.
///
/// Run `revcheck update` first to download the data.
#[derive(Parser)]
#[command(
    name = "revcheck",
    version = option_env!("depot_VERSION").unwrap_or("dev")
)]
struct Cli {
    /// Where the data lives [default: $XDG_CACHE_HOME/revcheck]. A Firefox
    /// profile's security_state/ directory works too.
    #[arg(short, long, global = true, env = "REVCHECK_DB")]
    db: Option<PathBuf>,

    /// Print nothing; only set the exit status.
    #[arg(short, long, global = true)]
    quiet: bool,

    /// Log more to stderr (-v for debugging, -vv for tracing).
    #[arg(short, long, global = true, action = clap::ArgAction::Count)]
    verbose: u8,

    #[command(subcommand)]
    command: Command,
}

#[derive(clap::Subcommand)]
enum Command {
    /// Download the latest CRLite filters and OneCRL.
    Update {
        /// The Remote Settings instance to download from.
        #[arg(long, value_enum, default_value = "prod")]
        instance: RemoteSettings,
        /// The CRLite filter channel.
        #[arg(long, value_enum, default_value = "default")]
        channel: FilterChannel,
    },
    /// Show what the data holds and how old it is.
    Status,
    /// Check the chains servers present, as HOST, HOST:PORT or an https:// URL.
    #[command(visible_alias = "https")]
    Host {
        #[arg(required = true, value_name = "HOST")]
        hosts: Vec<String>,
    },
    /// Check DER or PEM certificates, or PEM chains (leaf first), from files.
    #[command(visible_alias = "x509")]
    File {
        #[arg(required = true, value_name = "FILE")]
        files: Vec<PathBuf>,
    },
    /// Check certificates by their crt.sh ids.
    Crtsh {
        #[arg(required = true, value_name = "ID")]
        ids: Vec<String>,
    },
    /// Check every host in a list fetched from URL, one per line ('#'
    /// comments).
    #[command(visible_alias = "signoff")]
    HostsFrom {
        #[arg(value_name = "URL")]
        url: String,
    },
}

#[derive(clap::ValueEnum, Copy, Clone)]
enum FilterChannel {
    Default,
    Compat,
}

#[derive(clap::ValueEnum, Copy, Clone)]
enum RemoteSettings {
    Prod,
    Stage,
}

type Result<T> = std::result::Result<T, String>;

/// The verdict on one certificate or chain.
enum Verdict {
    Ok(String),
    Revoked(String),
    Error(String),
}

/// Writes verdicts to stdout as they come, and remembers the worst.
struct Report {
    quiet: bool,
    color: bool,
    revoked: usize,
    errors: usize,
    total: usize,
}

impl Report {
    fn new(quiet: bool) -> Self {
        let color = std::io::stdout().is_terminal() && std::env::var_os("NO_COLOR").is_none();
        Report {
            quiet,
            color,
            revoked: 0,
            errors: 0,
            total: 0,
        }
    }

    fn add(&mut self, name: &str, verdict: Verdict) {
        self.total += 1;
        let (label, code, why) = match &verdict {
            Verdict::Ok(why) => ("ok", "32", why),
            Verdict::Revoked(why) => {
                self.revoked += 1;
                ("revoked", "1;31", why)
            }
            Verdict::Error(why) => {
                self.errors += 1;
                ("error", "33", why)
            }
        };
        if self.quiet {
            return;
        }
        let label = if self.color {
            format!("\x1b[{code}m{label:<7}\x1b[0m")
        } else {
            format!("{label:<7}")
        };
        println!("{label}  {name}: {why}");
    }

    fn finish(self) -> ExitCode {
        if !self.quiet && self.total > 1 {
            eprintln!(
                "{} checked: {} revoked, {} error(s)",
                self.total, self.revoked, self.errors
            );
        }
        if self.revoked > 0 {
            ExitCode::from(1)
        } else if self.errors > 0 {
            ExitCode::from(2)
        } else {
            ExitCode::SUCCESS
        }
    }
}

/// What Firefox checks a chain against: OneCRL for every certificate in it,
/// then CRLite for the leaf. Unlike [`revocation::Revocations`], it says
/// what CRLite made of a chain that passes.
struct Checker {
    crlite: Database,
    onecrl: OneCrl,
}

impl Checker {
    /// Check a chain of DER certificates, leaf first.
    fn check<C: AsRef<[u8]>>(&self, chain: &[C]) -> Verdict {
        if chain.is_empty() {
            return Verdict::Error("no certificates found".into());
        }
        match self.onecrl.check_chain(chain) {
            Ok(Some((index, why))) => {
                let which = if index == 0 {
                    "the leaf".to_string()
                } else {
                    format!("intermediate {index}")
                };
                let by = match why {
                    onecrl::Revocation::IssuerAndSerial => "issuer and serial",
                    onecrl::Revocation::SubjectAndKey => "subject and key",
                };
                return Verdict::Revoked(format!(
                    "OneCRL revokes {which}{} by {by}",
                    subject(chain[index].as_ref())
                ));
            }
            Ok(None) => {}
            Err(e) => return Verdict::Error(e.to_string()),
        }
        match self.crlite.query_chain(chain) {
            Ok(Status::Revoked) => Verdict::Revoked("CRLite revokes the leaf".into()),
            Ok(Status::Good) => Verdict::Ok("not revoked".into()),
            Ok(Status::NotEnrolled) => {
                Verdict::Ok("not in OneCRL; issuer not enrolled in CRLite".into())
            }
            Ok(Status::NotCovered) => {
                Verdict::Ok("not in OneCRL; not covered by the CRLite filters".into())
            }
            Ok(Status::Expired) => {
                Verdict::Ok("not in OneCRL; expired, so CRLite can't say".into())
            }
            Err(e) => Verdict::Error(e.to_string()),
        }
    }
}

/// ` (CN)`, the certificate's common name, if it has one.
fn subject(der: &[u8]) -> String {
    X509::from_der(der)
        .ok()
        .and_then(|cert| {
            let entry = cert.subject_name().entries_by_nid(Nid::COMMONNAME).next()?;
            Some(format!(" ({})", entry.data().to_string().ok()?))
        })
        .unwrap_or_default()
}

fn get(url: &str, what: &str) -> Result<reqwest::blocking::Response> {
    reqwest::blocking::get(url)
        .and_then(|response| response.error_for_status())
        .map_err(|e| format!("could not fetch {what}: {e}"))
}

/// The host and port named by `HOST`, `HOST:PORT`, `[V6]:PORT` or a URL.
fn host_and_port(target: &str) -> Result<(String, u16)> {
    let rest = target
        .strip_prefix("https://")
        .unwrap_or(target)
        .split(['/', '?', '#'])
        .next()
        .unwrap_or_default();
    let (host, port) = if let Some(v6) = rest.strip_prefix('[') {
        let (host, after) = v6.split_once(']').ok_or("unclosed '['")?;
        (host, after.strip_prefix(':'))
    } else if rest.matches(':').count() > 1 {
        // A bare IPv6 address.
        (rest, None)
    } else {
        match rest.rsplit_once(':') {
            Some((host, port)) => (host, Some(port)),
            None => (rest, None),
        }
    };
    if host.is_empty() {
        return Err("no host".into());
    }
    let port = match port {
        Some(port) => port.parse().map_err(|_| format!("bad port {port:?}"))?,
        None => 443,
    };
    Ok((host.to_string(), port))
}

fn connector() -> Result<SslConnector> {
    // The point is to see the certificates whatever they are, so nothing is
    // verified.
    let mut builder =
        SslConnector::builder(SslMethod::tls_client()).map_err(|e| format!("tls error: {e}"))?;
    builder.set_verify(SslVerifyMode::NONE);
    Ok(builder.build())
}

fn check_hosts(checker: &Checker, connector: &SslConnector, hosts: &[&str], report: &mut Report) {
    for target in hosts {
        let verdict = match host_and_port(target) {
            Ok((host, port)) => match peer_chain(&host, port, connector) {
                Ok(chain) => checker.check(&chain),
                Err(e) => Verdict::Error(e),
            },
            Err(e) => Verdict::Error(e),
        };
        report.add(target, verdict);
    }
}

/// The chain a server presents, trying each of its addresses.
fn peer_chain(host: &str, port: u16, connector: &SslConnector) -> Result<Vec<Vec<u8>>> {
    let addrs = (host, port)
        .to_socket_addrs()
        .map_err(|e| format!("could not look up {host}: {e}"))?;
    let mut last = format!("{host} has no addresses");
    for addr in addrs {
        // Some servers consistently reset the first TLS connection, so try
        // each address twice.
        for _ in 0..2 {
            match peer_chain_at(host, &addr, connector) {
                Ok(chain) => return Ok(chain),
                Err(e) => {
                    debug!("{addr}: {e}");
                    last = e;
                }
            }
        }
    }
    Err(last)
}

fn peer_chain_at(host: &str, addr: &SocketAddr, connector: &SslConnector) -> Result<Vec<Vec<u8>>> {
    let sock = TcpStream::connect_timeout(addr, CONNECT_TIMEOUT)
        .map_err(|e| format!("could not connect to {addr}: {e}"))?;
    let mut config = connector
        .configure()
        .map_err(|e| format!("tls error: {e}"))?;
    config.set_verify_hostname(false);
    let tls = config
        .connect(host, sock)
        .map_err(|e| format!("tls handshake with {addr} failed: {e}"))?;
    // The chain as the server sent it, which on the client side includes
    // the leaf. Nothing was verified, so it's the chain the server would
    // have a client build on.
    let chain = tls
        .ssl()
        .peer_cert_chain()
        .ok_or("the server sent no certificates")?
        .iter()
        .map(|cert| cert.to_der())
        .collect::<std::result::Result<Vec<_>, _>>()
        .map_err(|e| format!("could not encode a certificate: {e}"))?;
    debug!("{} certificate(s) from {addr}", chain.len());
    Ok(chain)
}

fn check_files(checker: &Checker, files: &[PathBuf], report: &mut Report) {
    for file in files {
        let name = file.display().to_string();
        let verdict = match std::fs::read(file) {
            Ok(input) => {
                let chain = crlite::certificates(&input);
                debug!("{} certificate(s) in {name}", chain.len());
                checker.check(&chain)
            }
            Err(e) => Verdict::Error(format!("could not read: {e}")),
        };
        report.add(&name, verdict);
    }
}

fn check_crtsh(checker: &Checker, ids: &[String], report: &mut Report) {
    for id in ids {
        let verdict = get(&format!("https://crt.sh/?d={id}"), "the certificate")
            .and_then(|response| response.bytes().map_err(|e| e.to_string()))
            .map_or_else(Verdict::Error, |der| {
                checker.check(&crlite::certificates(&der))
            });
        report.add(&format!("crt.sh {id}"), verdict);
    }
}

fn update(dir: &Path, instance: RemoteSettings, channel: FilterChannel) -> Result<()> {
    let (instance, onecrl_instance) = match instance {
        RemoteSettings::Prod => (Instance::Prod, onecrl::Instance::Prod),
        RemoteSettings::Stage => (Instance::Stage, onecrl::Instance::Stage),
    };
    let channel = match channel {
        FilterChannel::Default => Channel::Default,
        FilterChannel::Compat => Channel::Compat,
    };
    crlite::update(dir, instance, channel).map_err(|e| format!("updating CRLite: {e}"))?;
    onecrl::update(&dir.join(ONECRL_FILE), onecrl_instance)
        .map_err(|e| format!("updating OneCRL: {e}"))?;
    Ok(())
}

fn load(dir: &Path) -> Result<Checker> {
    // A Firefox profile's security_state directory has the filters, but
    // neither the intermediates nor OneCRL, so fetch those if missing.
    if !dir.join(crlite::INTERMEDIATES_FILE).exists() {
        crlite::update_intermediates(dir).map_err(|e| e.to_string())?;
    }
    let crlite = Database::load(dir).map_err(|e| e.to_string())?;
    let onecrl_path = dir.join(ONECRL_FILE);
    let onecrl = if onecrl_path.exists() {
        OneCrl::load(&onecrl_path)
    } else {
        onecrl::update(&onecrl_path, onecrl::Instance::Prod)
    }
    .map_err(|e| e.to_string())?;
    debug!("{} OneCRL revocation(s)", onecrl.len());
    Ok(Checker { crlite, onecrl })
}

/// How long ago `time` was, roughly.
struct Age(Duration);

impl fmt::Display for Age {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let secs = self.0.as_secs();
        let (n, unit) = match secs {
            0..60 => (secs, "second"),
            60..3600 => (secs / 60, "minute"),
            3600..86400 => (secs / 3600, "hour"),
            _ => (secs / 86400, "day"),
        };
        write!(f, "{n} {unit}{} ago", if n == 1 { "" } else { "s" })
    }
}

fn age(time: SystemTime) -> Duration {
    SystemTime::now()
        .duration_since(time)
        .unwrap_or(Duration::ZERO)
}

fn default_db() -> Result<PathBuf> {
    let cache = std::env::var_os("XDG_CACHE_HOME")
        .filter(|dir| !dir.is_empty())
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".cache")))
        .ok_or("neither XDG_CACHE_HOME nor HOME is set; pass --db")?;
    Ok(cache.join("revcheck"))
}

fn run(cli: Cli) -> Result<ExitCode> {
    let db = match cli.db {
        Some(db) => db,
        None => default_db()?,
    };
    std::fs::create_dir_all(&db).map_err(|e| format!("could not create {}: {e}", db.display()))?;

    if let Command::Update { instance, channel } = cli.command {
        update(&db, instance, channel)?;
        let checker = load(&db)?;
        if !cli.quiet {
            eprintln!(
                "updated {}: {} CRLite filter(s), {} OneCRL revocation(s)",
                db.display(),
                checker.crlite.filter_count(),
                checker.onecrl.len()
            );
        }
        return Ok(ExitCode::SUCCESS);
    }

    let checker = load(&db).map_err(|e| {
        format!(
            "could not load the data in {}: {e}\n\
             hint: run `revcheck update` to download it",
            db.display()
        )
    })?;
    let newest = checker.crlite.newest_filter().map(age);
    if let Some(age) = newest
        && age > STALE_AFTER
    {
        warn!(
            "the CRLite filters are from {}; run `revcheck update`",
            Age(age)
        );
    }

    let mut report = Report::new(cli.quiet);
    match cli.command {
        Command::Update { .. } => unreachable!(),
        Command::Status => {
            if !cli.quiet {
                println!("data:    {}", db.display());
                print!("crlite:  {} filter(s)", checker.crlite.filter_count());
                match newest {
                    Some(age) => println!(", newest from {}", Age(age)),
                    None => println!(),
                }
                println!("onecrl:  {} revocation(s)", checker.onecrl.len());
            }
            return Ok(ExitCode::SUCCESS);
        }
        Command::Host { hosts } => {
            let hosts: Vec<&str> = hosts.iter().map(String::as_str).collect();
            check_hosts(&checker, &connector()?, &hosts, &mut report);
        }
        Command::File { files } => check_files(&checker, &files, &mut report),
        Command::Crtsh { ids } => check_crtsh(&checker, &ids, &mut report),
        Command::HostsFrom { url } => {
            let list = get(&url, "the host list")?
                .text()
                .map_err(|e| format!("could not read the host list: {e}"))?;
            let hosts: Vec<&str> = list
                .lines()
                .map(str::trim)
                .filter(|line| !(line.starts_with('#') || line.is_empty()))
                .collect();
            check_hosts(&checker, &connector()?, &hosts, &mut report);
        }
    }
    Ok(report.finish())
}

fn main() -> ExitCode {
    let cli = Cli::parse();

    let level = if cli.quiet {
        LevelFilter::Off
    } else {
        match cli.verbose {
            0 => LevelFilter::Warn,
            1 => LevelFilter::Debug,
            _ => LevelFilter::Trace,
        }
    };
    env_logger::Builder::new()
        .filter_module("crlite", level)
        .filter_module("onecrl", level)
        .filter_module(module_path!(), level)
        .format(|buf, record| {
            let level = match record.level() {
                log::Level::Warn => "warning".to_string(),
                level => level.as_str().to_ascii_lowercase(),
            };
            writeln!(buf, "revcheck: {level}: {}", record.args())
        })
        .init();

    let quiet = cli.quiet;
    run(cli).unwrap_or_else(|e| {
        if !quiet {
            eprintln!("revcheck: error: {e}");
        }
        ExitCode::from(2)
    })
}
