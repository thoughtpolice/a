// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Handshakes between a local server presenting a chain and a connector
//! that [`check_revocation`]s.

use std::net::{TcpListener, TcpStream};
use std::sync::Arc;

use clubcard_crlite::Encoding;
use crlite::{INTERMEDIATES_FILE, Intermediates};
use crlite_fixture::{Cert, Fixture, LEAF_NAME, ca, leaf, onecrl_by_issuer_and_serial};
use openssl::ssl::{HandshakeError, SslAcceptor, SslConnector, SslMethod};
use openssl::x509::{X509, X509VerifyResult};
use revocation::{Checker, ONECRL_FILE, Revocations};

use super::check_revocation;

/// The fixture's filter and intermediates, and OneCRL holding `records`.
fn checker(fixture: &Fixture, records: &[String]) -> Arc<Checker> {
    let dir = tempfile::tempdir().unwrap();
    fixture.write_filter(dir.path(), Encoding::V4);
    let intermediates = Intermediates::from_der_certs(fixture.enrolled());
    std::fs::write(
        dir.path().join(INTERMEDIATES_FILE),
        intermediates.encode().unwrap(),
    )
    .unwrap();
    let onecrl = format!(r#"{{"data": [{}]}}"#, records.join(","));
    std::fs::write(dir.path().join(ONECRL_FILE), onecrl).unwrap();
    Arc::new(Checker::new(Revocations::load(dir.path()).unwrap()))
}

/// Serve `chain` (leaf first) once, and connect to it trusting `anchor`;
/// the client's verify result if the handshake fails.
fn handshake(
    chain: &[&Cert],
    anchor: &Cert,
    checker: Arc<Checker>,
) -> Result<(), X509VerifyResult> {
    let mut acceptor = SslAcceptor::mozilla_intermediate_v5(SslMethod::tls()).unwrap();
    acceptor.set_private_key(&chain[0].key).unwrap();
    acceptor
        .set_certificate(&X509::from_der(&chain[0].der).unwrap())
        .unwrap();
    for cert in &chain[1..] {
        acceptor
            .add_extra_chain_cert(X509::from_der(&cert.der).unwrap())
            .unwrap();
    }
    let acceptor = acceptor.build();
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let server = std::thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        let _ = acceptor.accept(stream);
    });

    let mut connector = SslConnector::builder(SslMethod::tls()).unwrap();
    connector
        .cert_store_mut()
        .add_cert(X509::from_der(&anchor.der).unwrap())
        .unwrap();
    check_revocation(&mut connector, checker);
    let tcp = TcpStream::connect(addr).unwrap();
    let result = match connector.build().connect(LEAF_NAME, tcp) {
        Ok(_) => Ok(()),
        Err(HandshakeError::Failure(failed)) => Err(failed.ssl().verify_result()),
        Err(e) => panic!("handshake: {e}"),
    };
    server.join().unwrap();
    result
}

const REJECTED: Result<(), X509VerifyResult> = Err(X509VerifyResult::APPLICATION_VERIFICATION);

#[test]
fn crlite_revokes_a_leaf() {
    let fixture = Fixture::new();
    let checker = checker(&fixture, &[]);
    assert_eq!(
        handshake(&[&fixture.good], &fixture.ca, checker.clone()),
        Ok(())
    );
    assert_eq!(
        handshake(&[&fixture.revoked], &fixture.ca, checker),
        REJECTED
    );
}

#[test]
fn onecrl_revokes_an_intermediate() {
    let fixture = Fixture::new();
    let root = ca("Root", &[0x40], None, None);
    let intermediate = ca("Intermediate", &[0x41], Some(&root), None);
    let leaf = leaf(&intermediate, &[0x42]);
    let chain = [&leaf, &intermediate];

    assert_eq!(handshake(&chain, &root, checker(&fixture, &[])), Ok(()));
    let checker = checker(&fixture, &[onecrl_by_issuer_and_serial(&intermediate.der)]);
    assert_eq!(handshake(&chain, &root, checker), REJECTED);
}

#[test]
fn other_failures_keep_their_own_errors() {
    let fixture = Fixture::new();
    let stranger = ca("Stranger", &[0x60], None, None);
    let result = handshake(&[&fixture.good], &stranger, checker(&fixture, &[]));
    assert!(matches!(result, Err(e) if e != X509VerifyResult::APPLICATION_VERIFICATION));
}
