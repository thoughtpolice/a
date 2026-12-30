// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Digests as packs record them, without depending on REAPI's protos.
//!
//! `reapi-cas` has richer digest types, but it pulls in the generated
//! protos (prost and tonic), tokio, brotli, flate2 and fastcdc. A pack
//! needs a function code, a 32-byte hash and a size, so this module keeps
//! its own small representation, and callers convert at the edge.

use std::fmt;

use sha2::Digest as _;

use crate::error::{Error, Result};

/// A digest function, stored in a pack as one byte.
///
/// The byte is the REAPI `DigestFunction.Value` number, which REAPI never
/// renumbers, so a pack needs no table of its own and converting from a
/// request is a cast. Only functions with 32-byte hashes fit a pack:
///
/// | Code | Function   | This crate can verify it |
/// | ---- | ---------- | ------------------------ |
/// | 1    | SHA-256    | yes                      |
/// | 8    | SHA256TREE | no                       |
/// | 9    | BLAKE3     | yes                      |
///
/// Other non-zero codes are carried through unchanged, so GC can copy an
/// entry it cannot hash, but verifying its contents reports
/// [`Error::UnsupportedDigestFunction`]. Code 0 (REAPI's `UNKNOWN`) is
/// refused by writers and readers.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct DigestFunction(u8);

impl DigestFunction {
    /// SHA-256 (REAPI `SHA256`).
    pub const SHA256: DigestFunction = DigestFunction(1);
    /// SHA256TREE (REAPI `SHA256TREE`), which this crate stores but cannot
    /// hash.
    pub const SHA256TREE: DigestFunction = DigestFunction(8);
    /// BLAKE3 (REAPI `BLAKE3`).
    pub const BLAKE3: DigestFunction = DigestFunction(9);

    /// The function with this code. Fails for 0, which names no function.
    pub fn from_code(code: u8) -> Result<Self> {
        if code == 0 {
            return Err(Error::invalid("digest function code 0 names no function"));
        }
        Ok(DigestFunction(code))
    }

    /// The function a REAPI `DigestFunction.Value` names, if it fits a
    /// byte and is not `UNKNOWN`.
    pub fn from_reapi(value: i32) -> Option<Self> {
        u8::try_from(value)
            .ok()
            .and_then(|code| Self::from_code(code).ok())
    }

    /// The byte stored in a pack, which is also the REAPI value.
    pub const fn code(self) -> u8 {
        self.0
    }

    /// Whether [`Digest::verify`] can hash with this function.
    pub fn is_supported(self) -> bool {
        self == Self::SHA256 || self == Self::BLAKE3
    }

    /// The hash of `data`, for the functions this crate supports.
    pub fn hash(self, data: &[u8]) -> Result<[u8; 32]> {
        let mut hasher = Hasher::new(self)?;
        hasher.update(data);
        Ok(hasher.finish())
    }
}

impl fmt::Debug for DigestFunction {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match *self {
            Self::SHA256 => f.write_str("SHA256"),
            Self::SHA256TREE => f.write_str("SHA256TREE"),
            Self::BLAKE3 => f.write_str("BLAKE3"),
            DigestFunction(code) => write!(f, "DigestFunction({code})"),
        }
    }
}

/// An incremental hash for a supported [`DigestFunction`].
pub(crate) enum Hasher {
    Sha256(Box<sha2::Sha256>),
    Blake3(Box<blake3::Hasher>),
}

impl Hasher {
    pub(crate) fn new(function: DigestFunction) -> Result<Self> {
        match function {
            DigestFunction::SHA256 => Ok(Hasher::Sha256(Box::default())),
            DigestFunction::BLAKE3 => Ok(Hasher::Blake3(Box::default())),
            DigestFunction(code) => Err(Error::UnsupportedDigestFunction(code)),
        }
    }

    pub(crate) fn update(&mut self, data: &[u8]) {
        match self {
            Hasher::Sha256(h) => h.update(data),
            Hasher::Blake3(h) => {
                h.update(data);
            }
        }
    }

    pub(crate) fn finish(self) -> [u8; 32] {
        match self {
            Hasher::Sha256(h) => h.finalize().into(),
            // By name: `h.finalize()` is the `Digest` trait's when another
            // crate turns on blake3's "traits-preview".
            Hasher::Blake3(h) => *blake3::Hasher::finalize(&h).as_bytes(),
        }
    }
}

/// A blob's digest: the function, the 32-byte hash and the size in bytes.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Digest {
    pub function: DigestFunction,
    pub hash: [u8; 32],
    pub size: u64,
}

impl Digest {
    pub const fn new(function: DigestFunction, hash: [u8; 32], size: u64) -> Self {
        Digest {
            function,
            hash,
            size,
        }
    }

    /// The digest of `data` under `function`, for supported functions.
    pub fn of(function: DigestFunction, data: &[u8]) -> Result<Self> {
        Ok(Digest::new(
            function,
            function.hash(data)?,
            data.len() as u64,
        ))
    }

    /// Check that `data` has this digest: the size, then the hash.
    pub fn verify(&self, data: &[u8]) -> Result<()> {
        if data.len() as u64 != self.size {
            return Err(Error::SizeMismatch {
                expected: self.size,
                got: data.len() as u64,
            });
        }
        if self.function.hash(data)? != self.hash {
            return Err(Error::Digest(self.to_string()));
        }
        Ok(())
    }
}

impl fmt::Display for Digest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:?}:", self.function)?;
        for byte in self.hash {
            write!(f, "{byte:02x}")?;
        }
        write!(f, "/{}", self.size)
    }
}

impl fmt::Debug for Digest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Digest({self})")
    }
}
