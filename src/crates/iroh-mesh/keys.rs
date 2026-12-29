// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The keys a host and its members keep: each one's iroh identity, and
//! the join key that lets a member in.

use std::fmt;
use std::io::{self, Write as _};
use std::path::Path;
use std::str::FromStr;

use iroh::SecretKey;

/// The secret key at `path`, or a new one written there. The key is an
/// endpoint's identity, so it is kept: a host whose ID changed would
/// strand every member that knew it.
pub fn load_or_create_identity(path: &Path) -> io::Result<SecretKey> {
    let bytes = load_or_create(path, || SecretKey::generate().to_bytes())?;
    Ok(SecretKey::from_bytes(&bytes))
}

/// The secret a member proves it knows to join a host, and the host
/// proves back. A ticket carries a random one; a cluster's is derived from
/// its join code, so that everyone who knows the code has it.
#[derive(Clone, PartialEq, Eq)]
pub struct JoinKey(pub(crate) [u8; 32]);

impl JoinKey {
    pub fn generate() -> Self {
        Self(SecretKey::generate().to_bytes())
    }

    /// The key itself, to give to someone else who may join.
    pub fn to_bytes(&self) -> [u8; 32] {
        self.0
    }

    pub fn from_bytes(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    /// The key at `path`, or a new one written there.
    pub fn load_or_create(path: &Path) -> io::Result<Self> {
        Ok(Self(load_or_create(path, || Self::generate().0)?))
    }
}

impl fmt::Debug for JoinKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("JoinKey(..)")
    }
}

impl fmt::Display for JoinKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&hex::encode(self.0))
    }
}

impl FromStr for JoinKey {
    type Err = hex::FromHexError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        let mut key = [0; 32];
        hex::decode_to_slice(s.trim(), &mut key)?;
        Ok(Self(key))
    }
}

/// 32 bytes kept in hex at `path`, made with `new` the first time.
fn load_or_create(path: &Path, new: impl FnOnce() -> [u8; 32]) -> io::Result<[u8; 32]> {
    let text = keep(path, || hex::encode(new()))?;
    let mut bytes = [0; 32];
    hex::decode_to_slice(text.trim(), &mut bytes).map_err(|e| {
        io::Error::new(
            io::ErrorKind::InvalidData,
            format!("{}: {e}", path.display()),
        )
    })?;
    Ok(bytes)
}

/// The secret kept at `path`, or `new()`, written there first, readable by
/// the owner alone.
pub(crate) fn keep(path: &Path, new: impl FnOnce() -> String) -> io::Result<String> {
    match std::fs::read_to_string(path) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        read => return read,
    }
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    // Written whole beside it, then linked into place, which fails if
    // someone else got there first: theirs it is, then.
    let partial = path.with_extension(format!("partial.{}", std::process::id()));
    let mut options = std::fs::File::options();
    options.write(true).create(true).truncate(true);
    // Readable by its owner alone. On Windows the file takes its
    // directory's access control list, which in a user's profile (where
    // these are kept) admits the user, administrators and the system.
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut file = options.open(&partial)?;
    writeln!(file, "{}", new())?;
    file.sync_all()?;
    let linked = std::fs::hard_link(&partial, path);
    std::fs::remove_file(&partial)?;
    match linked {
        Ok(()) => {}
        Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
        Err(e) => return Err(e),
    }
    std::fs::read_to_string(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_are_kept_where_they_were_made() {
        let dir = tempfile::tempdir().unwrap();
        let identity = load_or_create_identity(&dir.path().join("identity")).unwrap();
        let again = load_or_create_identity(&dir.path().join("identity")).unwrap();
        assert_eq!(identity.public(), again.public());

        let join = JoinKey::load_or_create(&dir.path().join("join")).unwrap();
        assert_eq!(
            JoinKey::load_or_create(&dir.path().join("join")).unwrap(),
            join
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt as _;
            let mode = std::fs::metadata(dir.path().join("join"))
                .unwrap()
                .permissions()
                .mode();
            assert_eq!(mode & 0o777, 0o600);
        }
    }

    #[test]
    fn a_key_round_trips_in_hex() {
        let key = JoinKey::generate();
        assert_eq!(key.to_string().parse::<JoinKey>().unwrap(), key);
    }
}
