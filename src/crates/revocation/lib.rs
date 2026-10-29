// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Firefox's revocation checks, for a certificate chain a TLS client has
//! verified: OneCRL for every certificate in it (which is how a revoked
//! intermediate is caught), then CRLite for the leaf.
//!
//! The data lives in a directory laid out as `revcheck update` keeps it: the
//! CRLite filters and enrolled intermediates, and OneCRL as
//! [`ONECRL_FILE`]. A long-running client loads it into a [`Checker`] and
//! [`Checker::replace`]s it after each update:
//!
//! ```ignore
//! let checker = Arc::new(Checker::new(Revocations::update(dir, Instance::Prod)?));
//! // ...on a timer:
//! checker.replace(Revocations::update(dir, Instance::Prod)?);
//! // ...for each connection, with the chain the TLS library verified:
//! checker.check(&chain)?;
//! ```
//!
//! Like Firefox's, the checks are soft: a certificate CRLite doesn't cover,
//! or whose issuer isn't enrolled, passes. They fail closed on a
//! certificate they cannot parse.

use std::fmt;
use std::path::Path;
use std::sync::{Arc, RwLock};

/// The file in the directory that holds OneCRL.
pub const ONECRL_FILE: &str = "onecrl.json";

/// A Remote Settings instance to download from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Instance {
    Prod,
    Stage,
}

/// Why a chain is rejected.
#[derive(Debug)]
pub enum Revoked {
    /// OneCRL revokes certificate `index` of the chain.
    OneCrl {
        index: usize,
        why: onecrl::Revocation,
    },
    /// CRLite revokes the leaf.
    Crlite,
    /// A certificate could not be checked.
    Unchecked(String),
}

impl fmt::Display for Revoked {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Revoked::OneCrl { index, why } => {
                write!(
                    f,
                    "OneCRL revokes certificate {index} of the chain ({why:?})"
                )
            }
            Revoked::Crlite => f.write_str("CRLite revokes the leaf certificate"),
            Revoked::Unchecked(reason) => write!(f, "could not check revocation: {reason}"),
        }
    }
}

impl std::error::Error for Revoked {}

/// An error loading or updating the data.
#[derive(Debug)]
pub struct Error(String);

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

/// CRLite and OneCRL, as of one update.
pub struct Revocations {
    crlite: crlite::Database,
    onecrl: onecrl::OneCrl,
}

impl Revocations {
    pub fn new(crlite: crlite::Database, onecrl: onecrl::OneCrl) -> Self {
        Revocations { crlite, onecrl }
    }

    /// Load what `dir` holds. OneCRL must be there: without it, revoked
    /// intermediates would pass unremarked.
    pub fn load(dir: &Path) -> Result<Self, Error> {
        let crlite = crlite::Database::load(dir).map_err(|e| Error(e.to_string()))?;
        let onecrl =
            onecrl::OneCrl::load(&dir.join(ONECRL_FILE)).map_err(|e| Error(e.to_string()))?;
        Ok(Revocations { crlite, onecrl })
    }

    /// Bring `dir` up to date with `instance` (the default CRLite channel),
    /// and load it.
    pub fn update(dir: &Path, instance: Instance) -> Result<Self, Error> {
        let (crlite_instance, onecrl_instance) = match instance {
            Instance::Prod => (crlite::Instance::Prod, onecrl::Instance::Prod),
            Instance::Stage => (crlite::Instance::Stage, onecrl::Instance::Stage),
        };
        crlite::update(dir, crlite_instance, crlite::Channel::Default)
            .map_err(|e| Error(e.to_string()))?;
        onecrl::update(&dir.join(ONECRL_FILE), onecrl_instance)
            .map_err(|e| Error(e.to_string()))?;
        Self::load(dir)
    }

    /// Check a verified chain of DER certificates, leaf first. Pass the
    /// path the TLS library verified, not just what the peer sent: OneCRL
    /// can only revoke a certificate it is shown.
    pub fn check<C: AsRef<[u8]>>(&self, chain: &[C]) -> Result<(), Revoked> {
        let unchecked = |e: &dyn fmt::Display| Revoked::Unchecked(e.to_string());
        if let Some((index, why)) = self.onecrl.check_chain(chain).map_err(|e| unchecked(&e))? {
            return Err(Revoked::OneCrl { index, why });
        }
        match self.crlite.query_chain(chain).map_err(|e| unchecked(&e))? {
            crlite::Status::Revoked => Err(Revoked::Crlite),
            _ => Ok(()),
        }
    }
}

/// [`Revocations`] shared by every connection, replaceable after an update.
pub struct Checker {
    current: RwLock<Arc<Revocations>>,
}

impl Checker {
    pub fn new(revocations: Revocations) -> Self {
        Checker {
            current: RwLock::new(Arc::new(revocations)),
        }
    }

    /// Check a verified chain against the current [`Revocations`].
    pub fn check<C: AsRef<[u8]>>(&self, chain: &[C]) -> Result<(), Revoked> {
        self.current().check(chain)
    }

    /// Replace the [`Revocations`] checks use. Checks in progress finish
    /// against the old ones.
    pub fn replace(&self, revocations: Revocations) {
        *self.current.write().unwrap_or_else(|e| e.into_inner()) = Arc::new(revocations);
    }

    fn current(&self) -> Arc<Revocations> {
        self.current
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }
}

#[cfg(test)]
mod tests;
