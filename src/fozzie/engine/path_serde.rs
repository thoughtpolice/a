// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Lossless JSON serialization for filesystem paths.
//!
//! Serde's `PathBuf` representation rejects non-UTF-8 Unix paths. These
//! helpers keep the existing string representation for UTF-8 paths and encode
//! the raw bytes with base64 under a NUL-prefixed marker otherwise. Unix paths
//! cannot contain NUL, so the marker cannot collide with a literal path.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde::{Deserialize, Deserializer, Serializer};
use std::ffi::OsString;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};

const NON_UTF8_PREFIX: &str = "\0fozzie-base64:";

pub fn serialize<S>(path: &Path, serializer: S) -> Result<S::Ok, S::Error>
where
    S: Serializer,
{
    match path.to_str() {
        Some(text) => serializer.serialize_str(text),
        None => {
            let encoded = STANDARD.encode(path.as_os_str().as_bytes());
            serializer.serialize_str(&format!("{NON_UTF8_PREFIX}{encoded}"))
        }
    }
}

pub fn deserialize<'de, D>(deserializer: D) -> Result<PathBuf, D::Error>
where
    D: Deserializer<'de>,
{
    let text = String::deserialize(deserializer)?;
    if let Some(encoded) = text.strip_prefix(NON_UTF8_PREFIX) {
        let bytes = STANDARD.decode(encoded).map_err(serde::de::Error::custom)?;
        Ok(PathBuf::from(OsString::from_vec(bytes)))
    } else {
        Ok(PathBuf::from(text))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::{Deserialize, Serialize};

    #[derive(Debug, Deserialize, Eq, PartialEq, Serialize)]
    struct Holder {
        #[serde(with = "super")]
        path: PathBuf,
    }

    #[test]
    fn round_trips_utf8_and_non_utf8_paths() {
        for path in [
            PathBuf::from("/var/tmp/fozzie"),
            PathBuf::from(OsString::from_vec(b"/var/tmp/\xff/fozzie".to_vec())),
        ] {
            let holder = Holder { path };
            let encoded = serde_json::to_string(&holder).unwrap();
            let decoded: Holder = serde_json::from_str(&encoded).unwrap();
            assert_eq!(decoded, holder);
        }
    }
}
