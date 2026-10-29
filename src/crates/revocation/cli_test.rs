// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! revcheck, run against data built by the fixture.

use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use clubcard_crlite::Encoding;
use crlite::{INTERMEDIATES_FILE, Intermediates};
use crlite_fixture::{Cert, Fixture};
use openssl::ssl::{SslAcceptor, SslMethod};
use openssl::x509::X509;

struct Run {
    code: Option<i32>,
    stdout: String,
    stderr: String,
}

fn revcheck(db: &Path, args: &[&str]) -> Run {
    let exe = std::env::var("REVCHECK").expect("REVCHECK names the binary");
    let Output {
        status,
        stdout,
        stderr,
    } = Command::new(exe)
        .arg("--db")
        .arg(db)
        .args(args)
        .env_remove("REVCHECK_DB")
        .env("NO_COLOR", "1")
        .output()
        .unwrap();
    let run = Run {
        code: status.code(),
        stdout: String::from_utf8_lossy(&stdout).into_owned(),
        stderr: String::from_utf8_lossy(&stderr).into_owned(),
    };
    eprintln!("{}{}", run.stdout, run.stderr);
    run
}

fn database(fixture: &Fixture) -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    fixture.write_filter(dir.path(), Encoding::V3);
    let intermediates = Intermediates::from_der_certs(fixture.enrolled());
    std::fs::write(
        dir.path().join(INTERMEDIATES_FILE),
        intermediates.encode().unwrap(),
    )
    .unwrap();
    // Present, so that nothing is downloaded.
    std::fs::write(dir.path().join("onecrl.json"), r#"{"data": []}"#).unwrap();
    dir
}

/// root//src/crates/onecrl's copy of the eMudhra compromise: the chains from
/// https://emudhra.we-have-a-problem.com/ and the OneCRL records that revoke
/// their intermediates.
fn emudhra() -> PathBuf {
    let testdata = std::env::var("ONECRL_TESTDATA").expect("ONECRL_TESTDATA names the test data");
    PathBuf::from(testdata).join("testdata/emudhra")
}

#[test]
fn file() {
    let fixture = Fixture::new();
    let db = database(&fixture);
    let certs = tempfile::tempdir().unwrap();
    let good = certs.path().join("good.der");
    std::fs::write(&good, &fixture.good.der).unwrap();
    let revoked = certs.path().join("revoked.pem");
    let pem = X509::from_der(&fixture.revoked.der)
        .unwrap()
        .to_pem()
        .unwrap();
    std::fs::write(&revoked, pem).unwrap();
    let good = good.to_str().unwrap();
    let revoked = revoked.to_str().unwrap();

    let run = revcheck(db.path(), &["file", good]);
    assert_eq!(run.code, Some(0));
    assert_eq!(run.stdout, format!("ok       {good}: not revoked\n"));
    assert_eq!(run.stderr, "");

    // Anything revoked is an exit status of 1, with a line for each.
    let run = revcheck(db.path(), &["file", good, revoked]);
    assert_eq!(run.code, Some(1));
    assert!(
        run.stdout
            .contains(&format!("revoked  {revoked}: CRLite revokes the leaf\n"))
    );
    assert!(run.stderr.contains("2 checked: 1 revoked, 0 error(s)"));

    // Upstream's name for the subcommand still works.
    let run = revcheck(db.path(), &["-q", "x509", revoked]);
    assert_eq!(run.code, Some(1));
    assert_eq!(run.stdout, "");
    assert_eq!(run.stderr, "");

    // What can't be checked is an error, and an exit status of 2 if
    // nothing is revoked.
    let run = revcheck(db.path(), &["file", good, "missing.der"]);
    assert_eq!(run.code, Some(2));
    assert!(run.stdout.contains("error    missing.der: could not read"));
    let run = revcheck(db.path(), &["file", "missing.der", revoked]);
    assert_eq!(run.code, Some(1));
}

/// Serve `cert`, issued by `ca`, on a local port until the test ends.
fn serve(cert: &Cert, ca: &Cert) -> u16 {
    let mut acceptor = SslAcceptor::mozilla_intermediate_v5(SslMethod::tls()).unwrap();
    acceptor.set_private_key(&cert.key).unwrap();
    acceptor
        .set_certificate(&X509::from_der(&cert.der).unwrap())
        .unwrap();
    acceptor
        .add_extra_chain_cert(X509::from_der(&ca.der).unwrap())
        .unwrap();
    let acceptor = acceptor.build();

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            if let Ok(mut tls) = acceptor.accept(stream.unwrap()) {
                let _ = tls.shutdown();
            }
        }
    });
    port
}

#[test]
fn host() {
    let fixture = Fixture::new();
    let db = database(&fixture);
    let revoked = format!("127.0.0.1:{}", serve(&fixture.revoked, &fixture.ca));
    let good = format!("127.0.0.1:{}", serve(&fixture.good, &fixture.ca));

    let run = revcheck(db.path(), &["-v", "host", &good]);
    assert_eq!(run.code, Some(0));
    // The leaf, and the CA the server sends with it.
    assert!(
        run.stderr
            .contains("revcheck: debug: 2 certificate(s) from 127.0.0.1")
    );
    assert_eq!(run.stdout, format!("ok       {good}: not revoked\n"));

    let url = format!("https://{revoked}/some/path");
    let run = revcheck(db.path(), &["https", &good, &url]);
    assert_eq!(run.code, Some(1));
    assert!(
        run.stdout
            .contains(&format!("revoked  {url}: CRLite revokes the leaf\n"))
    );

    let run = revcheck(db.path(), &["host", "127.0.0.1:notaport"]);
    assert_eq!(run.code, Some(2));
    assert!(run.stdout.contains("bad port \"notaport\""));
}

#[test]
fn status() {
    let fixture = Fixture::new();
    let db = database(&fixture);
    let run = revcheck(db.path(), &["status"]);
    assert_eq!(run.code, Some(0));
    assert!(run.stdout.contains("crlite:  1 filter(s), newest from "));
    assert!(run.stdout.contains("onecrl:  0 revocation(s)"));
}

#[test]
fn no_data() {
    // With nothing to say which run's intermediates to fetch, loading fails
    // before anything is downloaded.
    let db = tempfile::tempdir().unwrap();
    let run = revcheck(db.path(), &["file", "missing.der"]);
    assert_eq!(run.code, Some(2));
    assert!(
        run.stderr
            .contains("revcheck: error: could not load the data in")
    );
    assert!(run.stderr.contains("no filter files found"));
    assert!(run.stderr.contains("hint: run `revcheck update`"));
}

#[test]
fn onecrl() {
    let fixture = Fixture::new();
    let db = database(&fixture);
    std::fs::copy(emudhra().join("onecrl.json"), db.path().join("onecrl.json")).unwrap();

    // Each chain's compromised intermediate is in OneCRL, which CRLite,
    // knowing only the leaves of enrolled intermediates, can't say.
    let revoked = emudhra().join("revoked");
    let mut chains: Vec<_> = std::fs::read_dir(&revoked)
        .unwrap()
        .map(|entry| entry.unwrap().path().to_str().unwrap().to_owned())
        .collect();
    chains.sort();
    let mut args = vec!["file"];
    args.extend(chains.iter().map(String::as_str));
    let run = revcheck(db.path(), &args);
    assert_eq!(run.code, Some(1));
    assert!(
        run.stdout
            .contains("OneCRL revokes intermediate 1 (EM DV TLS CA - G3B) by")
    );
    for chain in &chains {
        assert!(
            run.stdout
                .contains(&format!("revoked  {chain}: OneCRL revokes intermediate ")),
            "{chain}"
        );
    }

    // The leaf alone gives OneCRL nothing to go on.
    let certs = tempfile::tempdir().unwrap();
    let pem = std::fs::read_to_string(&chains[0]).unwrap();
    let end = "-----END CERTIFICATE-----\n";
    let leaf = certs.path().join("leaf.pem");
    std::fs::write(&leaf, &pem[..pem.find(end).unwrap() + end.len()]).unwrap();
    let run = revcheck(db.path(), &["file", leaf.to_str().unwrap()]);
    assert_eq!(run.code, Some(0));
    assert!(run.stdout.contains("issuer not enrolled in CRLite"));

    // Nor is an unrelated chain revoked.
    let good = emudhra().join("good/emudhra.we-have-a-problem.com.pem");
    let run = revcheck(db.path(), &["file", good.to_str().unwrap()]);
    assert_eq!(run.code, Some(0));
}
