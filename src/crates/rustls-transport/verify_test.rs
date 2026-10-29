// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: MIT OR Apache-2.0

//! Handshakes between a [`TlsAccept`] server presenting a chain and a client
//! built by [`client_config_with_revocation`].

use std::sync::Arc;

use accept::Accept as _;
use clubcard_crlite::Encoding;
use crlite::{INTERMEDIATES_FILE, Intermediates};
use crlite_fixture::{
    Cert, Fixture, LEAF_NAME, ca, leaf, onecrl_by_issuer_and_serial, onecrl_by_subject_and_key,
};
use revocation::{Checker, ONECRL_FILE, Revocations};
use rustls::pki_types::{CertificateDer, ServerName};
use rustls::{CertificateError, RootCertStore};
use tokio::net::{TcpListener, TcpStream};

use super::client_config_with_revocation;
use crate::{TlsAccept, server_config_from_pem};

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

fn pem(cert: &Cert) -> Vec<u8> {
    openssl::x509::X509::from_der(&cert.der)
        .unwrap()
        .to_pem()
        .unwrap()
}

/// Serve `chain` (leaf first) and connect to it trusting `anchors`; the
/// client's verdict.
async fn handshake(
    chain: &[&Cert],
    anchors: &[&Cert],
    checker: Arc<Checker>,
) -> Result<(), rustls::Error> {
    let provider = rustls_boring::arc_provider();
    let chain_pem: Vec<u8> = chain.iter().flat_map(|cert| pem(cert)).collect();
    let key_pem = chain[0].key.private_key_to_pem_pkcs8().unwrap();
    let server = server_config_from_pem(provider.clone(), &chain_pem, &key_pem).unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let mut acceptor = TlsAccept::new(listener, Arc::new(server));
    let server = tokio::spawn(async move { while let Ok(Some(_)) = acceptor.accept().await {} });

    let mut roots = RootCertStore::empty();
    for anchor in anchors {
        roots.add(CertificateDer::from(anchor.der.clone())).unwrap();
    }
    let config = client_config_with_revocation(provider, Arc::new(roots), checker).unwrap();
    let connector = tokio_rustls::TlsConnector::from(Arc::new(config));
    let tcp = TcpStream::connect(addr).await.unwrap();
    let result = connector
        .connect(ServerName::try_from(LEAF_NAME).unwrap(), tcp)
        .await
        .map(drop)
        .map_err(|e| {
            *e.into_inner()
                .and_then(|e| e.downcast::<rustls::Error>().ok())
                .expect("a rustls error")
        });
    server.abort();
    result
}

const REVOKED: Result<(), rustls::Error> =
    Err(rustls::Error::InvalidCertificate(CertificateError::Revoked));

#[tokio::test]
async fn crlite_revokes_a_leaf() {
    let fixture = Fixture::new();
    let checker = checker(&fixture, &[]);
    let ca = &fixture.ca;
    assert_eq!(
        handshake(&[&fixture.good], &[ca], checker.clone()).await,
        Ok(())
    );
    assert_eq!(
        handshake(&[&fixture.revoked], &[ca], checker).await,
        REVOKED
    );
}

#[tokio::test]
async fn onecrl_revokes_an_intermediate() {
    let fixture = Fixture::new();
    let root = ca("Root", &[0x40], None, None);
    let intermediate = ca("Intermediate", &[0x41], Some(&root), None);
    let leaf = leaf(&intermediate, &[0x42]);
    let chain = [&leaf, &intermediate];

    assert_eq!(
        handshake(&chain, &[&root], checker(&fixture, &[])).await,
        Ok(())
    );
    let checker = checker(&fixture, &[onecrl_by_issuer_and_serial(&intermediate.der)]);
    assert_eq!(handshake(&chain, &[&root], checker).await, REVOKED);
}

#[tokio::test]
async fn a_revoked_path_gives_way_to_another() {
    // The intermediate under the first root is revoked; its cross-sign by
    // the second is not, and the server sends both.
    let fixture = Fixture::new();
    let root = ca("Root", &[0x40], None, None);
    let other_root = ca("Other Root", &[0x50], None, None);
    let intermediate = ca("Intermediate", &[0x41], Some(&root), None);
    let cross = ca(
        "Intermediate",
        &[0x51],
        Some(&other_root),
        Some(&intermediate.key),
    );
    let leaf = leaf(&intermediate, &[0x42]);
    let chain = [&leaf, &intermediate, &cross];
    let anchors = [&root, &other_root];

    let checker_one = checker(&fixture, &[onecrl_by_issuer_and_serial(&intermediate.der)]);
    assert_eq!(handshake(&chain, &anchors, checker_one).await, Ok(()));

    // Revoked by its key, the intermediate leaves no path.
    let checker_both = checker(&fixture, &[onecrl_by_subject_and_key(&intermediate.der)]);
    assert_eq!(handshake(&chain, &anchors, checker_both).await, REVOKED);
}

#[tokio::test]
async fn untrusted_servers_fail_as_before() {
    let fixture = Fixture::new();
    let stranger = ca("Stranger", &[0x60], None, None);
    let result = handshake(&[&fixture.good], &[&stranger], checker(&fixture, &[])).await;
    assert_eq!(
        result,
        Err(rustls::Error::InvalidCertificate(
            CertificateError::UnknownIssuer
        ))
    );
}
