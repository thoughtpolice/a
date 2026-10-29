// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: MIT OR Apache-2.0

//! Verifying servers' certificates with Firefox's revocation checks, for
//! rustls clients: see [`RevocationCheckingVerifier`].

use std::cell::RefCell;
use std::fmt;
use std::sync::Arc;

use revocation::{Checker, Revoked};
use rustls::client::WebPkiServerVerifier;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::{CryptoProvider, WebPkiSupportedAlgorithms};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{CertificateError, DigitallySignedStruct, OtherError, RootCertStore, SignatureScheme};

/// A [`ServerCertVerifier`] that verifies as rustls's WebPKI verifier does,
/// then checks the verified path against CRLite and OneCRL.
///
/// As in Firefox, a revoked certificate rules out only the paths through
/// it: a server is rejected when every path it presents is revoked, not
/// when it merely sends, say, a revoked cross-sign beside a good one.
pub struct RevocationCheckingVerifier {
    inner: Arc<WebPkiServerVerifier>,
    roots: Arc<RootCertStore>,
    algorithms: WebPkiSupportedAlgorithms,
    revocations: Arc<Checker>,
}

impl RevocationCheckingVerifier {
    pub fn new(
        provider: Arc<CryptoProvider>,
        roots: Arc<RootCertStore>,
        revocations: Arc<Checker>,
    ) -> Result<Self, rustls::client::VerifierBuilderError> {
        let algorithms = provider.signature_verification_algorithms;
        let inner = WebPkiServerVerifier::builder_with_provider(roots.clone(), provider).build()?;
        Ok(Self {
            inner,
            roots,
            algorithms,
            revocations,
        })
    }
}

impl fmt::Debug for RevocationCheckingVerifier {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("RevocationCheckingVerifier")
            .field("inner", &self.inner)
            .finish_non_exhaustive()
    }
}

impl ServerCertVerifier for RevocationCheckingVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp_response: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        // Everything but revocation, rustls's way, with its errors.
        self.inner.verify_server_cert(
            end_entity,
            intermediates,
            server_name,
            ocsp_response,
            now,
        )?;

        // Then build the paths again, rejecting those with a revoked
        // certificate in them, so that path building moves on to the next.
        let cert = webpki::EndEntityCert::try_from(end_entity)
            .map_err(|_| rustls::Error::InvalidCertificate(CertificateError::BadEncoding))?;
        let rejected: RefCell<Option<Revoked>> = RefCell::new(None);
        let check = |path: &webpki::VerifiedPath<'_>| {
            let chain: Vec<CertificateDer<'_>> = std::iter::once(end_entity.clone())
                .chain(path.intermediate_certificates().map(|cert| cert.der()))
                .collect();
            self.revocations.check(&chain).map_err(|revoked| {
                tracing::debug!("rejecting a path to {server_name:?}: {revoked}");
                *rejected.borrow_mut() = Some(revoked);
                webpki::Error::CertRevoked
            })
        };
        let result = cert.verify_for_usage(
            self.algorithms.all,
            &self.roots.roots,
            intermediates,
            now,
            webpki::KeyUsage::server_auth(),
            None,
            Some(&check),
        );
        match result {
            Ok(_) => Ok(ServerCertVerified::assertion()),
            Err(webpki::Error::CertRevoked) => {
                tracing::info!(
                    "rejecting {server_name:?}: every verified path is revoked; the last: {}",
                    rejected
                        .borrow()
                        .as_ref()
                        .map_or_else(String::new, ToString::to_string)
                );
                Err(rustls::Error::InvalidCertificate(CertificateError::Revoked))
            }
            // The paths verified once already, so this would be a
            // disagreement with rustls about them; fail closed.
            Err(e) => Err(rustls::Error::InvalidCertificate(CertificateError::Other(
                OtherError(Arc::new(e)),
            ))),
        }
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        self.inner.verify_tls12_signature(message, cert, dss)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        self.inner.verify_tls13_signature(message, cert, dss)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.inner.supported_verify_schemes()
    }
}

/// Build a TLS 1.3 [`rustls::ClientConfig`] that trusts `roots` and checks
/// servers' certificates against `revocations`. Set its ALPN protocols as
/// the protocol on top needs.
pub fn client_config_with_revocation(
    provider: Arc<CryptoProvider>,
    roots: Arc<RootCertStore>,
    revocations: Arc<Checker>,
) -> Result<rustls::ClientConfig, Box<dyn std::error::Error + Send + Sync>> {
    let verifier = RevocationCheckingVerifier::new(provider.clone(), roots, revocations)?;
    Ok(rustls::ClientConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth())
}

#[cfg(test)]
#[path = "verify_test.rs"]
mod tests;
