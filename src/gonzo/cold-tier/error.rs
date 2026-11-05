// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The one error type of the crate, with the kinds callers act on.

use std::fmt;

/// What kind of failure an [`Error`] is. Both backends, and every path
/// through a grant, report the same kinds for the same situations.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum ErrorKind {
    /// The pack, or the multipart upload, does not exist. A reader holding
    /// a cached location drops it and asks again.
    NotFound,
    /// A create-only write found a pack already under its ID, and this
    /// call did not put it there, or cannot tell that it did: a holder's
    /// presigned PUT that was replayed after an attempt that took effect
    /// fails its own precondition. [`check_pack`](crate::check_pack)
    /// tells whether the pack in place is the one claimed.
    AlreadyExists,
    /// The range starts at or past the end of the pack.
    InvalidRange,
    /// The grant has expired. Ask for a new one.
    Expired,
    /// The grant is not good for this: another operation or pack, altered,
    /// issued by someone else, or of a kind this holder cannot carry out.
    Refused,
    /// A transient failure that left nothing changed. Retrying is safe.
    Unavailable,
    /// A write failed in a way that may or may not have taken effect, such
    /// as a server error after retries or a failed directory sync after the
    /// pack became visible. Retrying is safe, since writes are create-only
    /// or idempotent, but the pack may be there already.
    OutcomeUnknown,
    /// The pack in place is not the one claimed: another length, footer
    /// or pack ID, or not a pack at all.
    Mismatch,
    /// The arguments cannot work anywhere: an empty pack, an empty range,
    /// misnumbered or too small multipart parts, a malformed upload ID.
    Invalid,
    /// Anything else.
    Other,
}

impl ErrorKind {
    /// Whether trying again may succeed: [`Unavailable`](Self::Unavailable)
    /// and [`OutcomeUnknown`](Self::OutcomeUnknown).
    pub fn is_retryable(self) -> bool {
        matches!(self, Self::Unavailable | Self::OutcomeUnknown)
    }
}

impl fmt::Display for ErrorKind {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::NotFound => "not found",
            Self::AlreadyExists => "already exists",
            Self::InvalidRange => "invalid range",
            Self::Expired => "grant expired",
            Self::Refused => "grant refused",
            Self::Unavailable => "unavailable",
            Self::OutcomeUnknown => "outcome unknown",
            Self::Mismatch => "mismatch",
            Self::Invalid => "invalid",
            Self::Other => "error",
        })
    }
}

/// A failed cold-tier operation.
///
/// Messages never hold a presigned URL's query or a grant's token, which
/// grant access to whoever reads them, so errors can be logged and sent
/// across the network as they are.
pub struct Error {
    kind: ErrorKind,
    message: String,
    source: Option<Box<dyn std::error::Error + Send + Sync>>,
}

impl Error {
    /// An error of `kind`. Proxies use this to rebuild an error that
    /// crossed the network as its kind and message.
    pub fn new(kind: ErrorKind, message: impl Into<String>) -> Self {
        Error {
            kind,
            message: message.into(),
            source: None,
        }
    }

    /// This error, caused by `source`.
    pub fn with_source(mut self, source: impl std::error::Error + Send + Sync + 'static) -> Self {
        self.source = Some(Box::new(source));
        self
    }

    pub fn kind(&self) -> ErrorKind {
        self.kind
    }

    /// The message, without the kind or the source.
    pub fn message(&self) -> &str {
        &self.message
    }

    pub(crate) fn invalid(message: impl Into<String>) -> Self {
        Self::new(ErrorKind::Invalid, message)
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} ({})", self.message, self.kind)?;
        if let Some(source) = &self.source {
            write!(f, ": {source}")?;
        }
        Ok(())
    }
}

impl fmt::Debug for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Error")
            .field("kind", &self.kind)
            .field("message", &self.message)
            .field("source", &self.source)
            .finish()
    }
}

impl std::error::Error for Error {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        self.source
            .as_deref()
            .map(|e| e as &(dyn std::error::Error + 'static))
    }
}

pub type Result<T, E = Error> = std::result::Result<T, E>;
