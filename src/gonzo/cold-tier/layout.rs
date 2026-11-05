// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Where packs live in the bucket: `<root>/packs/<hh>/<pack id>`.

use blob_pack::PackId;

use crate::error::{Error, Result};

/// The directory under the root that holds every pack.
pub const PACKS: &str = "packs";

/// How the names of temporary files start. The directory backend writes a
/// pack under such a name before publishing it; nothing else should.
pub const TEMP_PREFIX: &str = ".tmp.";

/// The key layout under one root prefix.
///
/// A pack's key is `<root>/packs/<hh>/<id>`, where `hh` is
/// [`PackId::shard`] as two lowercase hex digits and `<id>` the ID's 32
/// lowercase hex digits; with an empty root it is `packs/<hh>/<id>`. The
/// shard comes from the ID's random bits, so packs made in the same
/// millisecond spread over 256 prefixes, each with S3's own request rate.
/// Every pack has exactly one key and every pack key exactly one pack.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Layout {
    /// The root without a trailing `/`, possibly empty.
    root: String,
}

/// What a key under the root is, as [`Layout::classify`] sees it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum KeyKind {
    /// The key of this pack.
    Pack(PackId),
    /// A temporary file in a shard: a pack being written, or one a crash
    /// left behind.
    Temporary,
    /// Under `packs/` but neither a pack nor a temporary file: a wrong
    /// shard, a malformed ID, a nested key or anything else.
    Foreign,
    /// Not under this root's `packs/` at all.
    Outside,
}

impl Layout {
    /// The layout under `root`, which is empty or `/`-separated segments
    /// such as `stores/main`. A trailing `/` is dropped. Segments may not be
    /// empty, `.` or `..`, or hold control characters or backslashes, so a
    /// root maps onto a directory path as safely as onto a key prefix.
    pub fn new(root: &str) -> Result<Self> {
        let trimmed = root.strip_suffix('/').unwrap_or(root);
        if root.starts_with('/') {
            return Err(Error::invalid(format!("invalid root prefix {root:?}")));
        }
        if !trimmed.is_empty() {
            for segment in trimmed.split('/') {
                let bad = segment.is_empty()
                    || segment == "."
                    || segment == ".."
                    || segment.chars().any(|c| c.is_control() || c == '\\');
                if bad {
                    return Err(Error::invalid(format!("invalid root prefix {root:?}")));
                }
            }
        }
        Ok(Layout {
            root: trimmed.to_string(),
        })
    }

    /// The root, without a trailing `/`.
    pub fn root(&self) -> &str {
        &self.root
    }

    /// The prefix every pack key starts with, ending in `/`.
    pub fn packs_prefix(&self) -> String {
        if self.root.is_empty() {
            format!("{PACKS}/")
        } else {
            format!("{}/{PACKS}/", self.root)
        }
    }

    /// The prefix of the keys in shard `shard`, ending in `/`.
    pub fn shard_prefix(&self, shard: u8) -> String {
        format!("{}{shard:02x}/", self.packs_prefix())
    }

    /// The key of pack `id`.
    pub fn key(&self, id: PackId) -> String {
        format!("{}{id}", self.shard_prefix(id.shard()))
    }

    /// The pack whose key is `key`, if it is one.
    pub fn pack_id(&self, key: &str) -> Option<PackId> {
        match self.classify(key) {
            KeyKind::Pack(id) => Some(id),
            _ => None,
        }
    }

    /// What `key` is. This never fails: listings meet whatever is in the
    /// bucket and report what is not a pack rather than stopping on it.
    pub fn classify(&self, key: &str) -> KeyKind {
        let Some(rest) = key.strip_prefix(&self.packs_prefix()) else {
            return KeyKind::Outside;
        };
        let Some((shard, name)) = rest.split_once('/') else {
            return KeyKind::Foreign;
        };
        let Some(shard) = parse_shard(shard) else {
            return KeyKind::Foreign;
        };
        classify_name(shard, name)
    }
}

/// What the entry `name` in the directory of shard `shard` is.
pub(crate) fn classify_name(shard: u8, name: &str) -> KeyKind {
    if name.starts_with(TEMP_PREFIX) && !name.contains('/') {
        return KeyKind::Temporary;
    }
    match name.parse::<PackId>() {
        Ok(id) if id.shard() == shard => KeyKind::Pack(id),
        _ => KeyKind::Foreign,
    }
}

/// The shard named by two lowercase hex digits.
pub(crate) fn parse_shard(digits: &str) -> Option<u8> {
    let bytes = digits.as_bytes();
    let nibble = |c: u8| match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        _ => None,
    };
    match bytes {
        [hi, lo] => Some(nibble(*hi)? << 4 | nibble(*lo)?),
        _ => None,
    }
}
