// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

use std::path::{Path, PathBuf};

use clubcard_crlite::Encoding;
use crlite::{INTERMEDIATES_FILE, Intermediates};
use crlite_fixture::{
    Fixture, ca, leaf, onecrl_by_issuer_and_serial as by_issuer_and_serial,
    onecrl_by_subject_and_key as by_subject_and_key,
};
use onecrl::Revocation;
use x509_parser::pem::Pem;

use crate::{Checker, ONECRL_FILE, Revocations, Revoked};

/// The fixture's filter and intermediates in a directory, with OneCRL
/// holding `records`.
fn directory(fixture: &Fixture, records: &[String]) -> tempfile::TempDir {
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
    dir
}

fn load(dir: &Path) -> Revocations {
    Revocations::load(dir).unwrap()
}

#[test]
fn crlite_revokes_the_leaf() {
    let fixture = Fixture::new();
    let dir = directory(&fixture, &[]);
    let revocations = load(dir.path());
    let ca = &fixture.ca.der;
    assert!(matches!(
        revocations.check(&[&fixture.revoked.der, ca]),
        Err(Revoked::Crlite)
    ));
    // The issuer from the enrolled intermediates, when the chain lacks it.
    assert!(matches!(
        revocations.check(&[&fixture.revoked.der]),
        Err(Revoked::Crlite)
    ));
    revocations.check(&[&fixture.good.der, ca]).unwrap();
    // Not covered, and not enrolled: soft, as in Firefox.
    revocations.check(&[&fixture.not_covered.der, ca]).unwrap();
    revocations.check(&[&fixture.unenrolled.der]).unwrap();
}

#[test]
fn onecrl_revokes_an_intermediate() {
    let fixture = Fixture::new();
    let root = ca("Root", &[0x40], None, None);
    let intermediate = ca("Intermediate", &[0x41], Some(&root), None);
    let leaf = leaf(&intermediate, &[0x42]);
    let chain = [&leaf.der, &intermediate.der, &root.der];

    load(directory(&fixture, &[]).path()).check(&chain).unwrap();

    let dir = directory(&fixture, &[by_issuer_and_serial(&intermediate.der)]);
    assert!(matches!(
        load(dir.path()).check(&chain),
        Err(Revoked::OneCrl {
            index: 1,
            why: Revocation::IssuerAndSerial
        })
    ));
}

#[test]
fn onecrl_revokes_every_certificate_for_a_key() {
    let fixture = Fixture::new();
    let root = ca("Root", &[0x40], None, None);
    let other_root = ca("Other Root", &[0x50], None, None);
    let intermediate = ca("Intermediate", &[0x41], Some(&root), None);
    // The same subject and key, under the other root.
    let cross = ca(
        "Intermediate",
        &[0x51],
        Some(&other_root),
        Some(&intermediate.key),
    );
    let leaf = leaf(&intermediate, &[0x42]);

    let dir = directory(&fixture, &[by_subject_and_key(&intermediate.der)]);
    let revocations = load(dir.path());
    let chains = [
        [&leaf.der, &intermediate.der, &root.der],
        [&leaf.der, &cross.der, &other_root.der],
    ];
    for chain in chains {
        assert!(matches!(
            revocations.check(&chain),
            Err(Revoked::OneCrl {
                index: 1,
                why: Revocation::SubjectAndKey
            })
        ));
    }
}

/// root//src/crates/onecrl's copy of the eMudhra compromise.
fn emudhra() -> PathBuf {
    let testdata = std::env::var("ONECRL_TESTDATA").expect("ONECRL_TESTDATA names the test data");
    PathBuf::from(testdata).join("testdata/emudhra")
}

fn pem_chain(path: &Path) -> Vec<Vec<u8>> {
    let pem = std::fs::read(path).unwrap();
    Pem::iter_from_buffer(&pem)
        .map(|block| block.unwrap().contents)
        .collect()
}

#[test]
fn the_emudhra_chains_are_revoked() {
    let fixture = Fixture::new();
    let dir = directory(&fixture, &[]);
    std::fs::copy(emudhra().join("onecrl.json"), dir.path().join(ONECRL_FILE)).unwrap();
    let revocations = load(dir.path());
    let mut count = 0;
    for entry in std::fs::read_dir(emudhra().join("revoked")).unwrap() {
        let path = entry.unwrap().path();
        let result = revocations.check(&pem_chain(&path));
        assert!(
            matches!(result, Err(Revoked::OneCrl { .. })),
            "{}: {result:?}",
            path.display()
        );
        count += 1;
    }
    assert_eq!(count, 16);
    revocations
        .check(&pem_chain(
            &emudhra().join("good/emudhra.we-have-a-problem.com.pem"),
        ))
        .unwrap();
}

#[test]
fn onecrl_is_required() {
    let fixture = Fixture::new();
    let dir = directory(&fixture, &[]);
    std::fs::remove_file(dir.path().join(ONECRL_FILE)).unwrap();
    assert!(Revocations::load(dir.path()).is_err());
}

#[test]
fn a_replacement_applies_to_later_checks() {
    let fixture = Fixture::new();
    let root = ca("Root", &[0x40], None, None);
    let intermediate = ca("Intermediate", &[0x41], Some(&root), None);
    let leaf = leaf(&intermediate, &[0x42]);
    let chain = [&leaf.der, &intermediate.der, &root.der];

    let checker = Checker::new(load(directory(&fixture, &[]).path()));
    checker.check(&chain).unwrap();
    let dir = directory(&fixture, &[by_issuer_and_serial(&intermediate.der)]);
    checker.replace(load(dir.path()));
    assert!(matches!(
        checker.check(&chain),
        Err(Revoked::OneCrl { index: 1, .. })
    ));
}

#[test]
fn what_cannot_be_parsed_fails_closed() {
    let fixture = Fixture::new();
    let revocations = load(directory(&fixture, &[]).path());
    assert!(matches!(
        revocations.check(&[b"not a certificate"]),
        Err(Revoked::Unchecked(_))
    ));
    assert!(matches!(
        revocations.check::<Vec<u8>>(&[]),
        Err(Revoked::Unchecked(_))
    ));
}
