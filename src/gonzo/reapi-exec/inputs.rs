// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Laying out an action's input root.
//!
//! The tree's directories are read a level at a time, a batch per level,
//! and kept in memory, since the same toolchain directories appear under
//! action after action. Its files come from a [`FileCache`], and are
//! copied out of it under [`hermetic_run::writing_input`], so that a
//! command spawned meanwhile cannot hold one open for writing.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use anyhow::{Context as _, Result};
use prost::Message as _;

use protos::build::bazel::remote::execution::v2::Directory;
use reapi_cas::{Digest, DigestFn};

use reflink_cache::FileCache;

use crate::Blobs;

/// Directories kept in memory.
const DIRECTORY_CACHE_ENTRIES: usize = 100_000;

/// A tree's directories, by digest.
type Tree = HashMap<Digest, Arc<Directory>>;

/// See the module documentation.
pub struct Inputs {
    files: Arc<FileCache>,
    directories: quick_cache::sync::Cache<(DigestFn, Digest), Arc<Directory>>,
}

impl Inputs {
    pub fn new(files: Arc<FileCache>) -> Self {
        Self {
            files,
            directories: quick_cache::sync::Cache::new(DIRECTORY_CACHE_ENTRIES),
        }
    }

    /// Lay out the tree rooted at `root` in `dest`, an empty directory.
    pub async fn materialize(
        &self,
        cas: &dyn Blobs,
        function: DigestFn,
        root: &Digest,
        dest: &Path,
    ) -> Result<()> {
        let tree = self.tree(cas, function, root).await?;
        let files: Vec<Digest> = tree
            .values()
            .flat_map(|dir| &dir.files)
            .map(|file| node_digest(file.digest.as_ref(), "file", &file.name))
            .collect::<Result<_>>()?;
        let pinned = self.files.fetch(&FromCas(cas), function, &files).await?;

        let files = self.files.clone();
        let (root, dest) = (*root, dest.to_path_buf());
        let laid_out =
            tokio::task::spawn_blocking(move || lay_out(&files, function, &tree, &root, &dest))
                .await?;
        drop(pinned);
        laid_out
    }

    /// Every directory of the tree rooted at `root`.
    async fn tree(&self, cas: &dyn Blobs, function: DigestFn, root: &Digest) -> Result<Tree> {
        let mut tree = Tree::new();
        let mut level = vec![*root];
        while !level.is_empty() {
            let mut found = Vec::new();
            let mut fetch = Vec::new();
            let mut queued = HashSet::new();
            for digest in level.drain(..) {
                if tree.contains_key(&digest) {
                    continue;
                }
                match self.directories.get(&(function, digest)) {
                    Some(dir) => {
                        tree.insert(digest, dir.clone());
                        found.push(dir);
                    }
                    None => {
                        if queued.insert(digest) {
                            fetch.push(digest);
                        }
                    }
                }
            }
            for (digest, data) in cas.read_blobs(function, &fetch).await? {
                let dir = Directory::decode(data.as_ref())
                    .with_context(|| format!("input directory {digest} does not decode"))?;
                reapi_client::check_entry_names(&dir)
                    .with_context(|| format!("input directory {digest}"))?;
                let dir = Arc::new(dir);
                self.directories.insert((function, digest), dir.clone());
                tree.insert(digest, dir.clone());
                found.push(dir);
            }
            for dir in found {
                for sub in &dir.directories {
                    level.push(node_digest(sub.digest.as_ref(), "directory", &sub.name)?);
                }
            }
        }
        Ok(tree)
    }
}

fn lay_out(
    files: &FileCache,
    function: DigestFn,
    tree: &Tree,
    digest: &Digest,
    path: &Path,
) -> Result<()> {
    let dir = tree
        .get(digest)
        .with_context(|| format!("directory {digest} is not in the tree"))?;
    for file in &dir.files {
        let dest = path.join(&file.name);
        let digest = node_digest(file.digest.as_ref(), "file", &file.name)?;
        copy_input(files, function, &digest, file.is_executable, &dest)
            .with_context(|| format!("creating {}", dest.display()))?;
    }
    for symlink in &dir.symlinks {
        let dest = path.join(&symlink.name);
        std::os::unix::fs::symlink(&symlink.target, &dest)
            .with_context(|| format!("creating {}", dest.display()))?;
    }
    for sub in &dir.directories {
        let dest = path.join(&sub.name);
        std::fs::create_dir(&dest).with_context(|| format!("creating {}", dest.display()))?;
        let digest = node_digest(sub.digest.as_ref(), "directory", &sub.name)?;
        lay_out(files, function, tree, &digest, &dest)?;
    }
    Ok(())
}

/// The CAS, as the [`FileCache`] fetches from it.
struct FromCas<'a>(&'a dyn Blobs);

impl reflink_cache::Fetch for FromCas<'_> {
    async fn fetch_to_files(
        &self,
        function: DigestFn,
        blobs: Vec<(Digest, PathBuf)>,
    ) -> Result<()> {
        self.0.read_to_files(function, blobs).await
    }
}

/// Copy the cached file with `digest` to `dest`, where a command may run
/// it.
pub(crate) fn copy_input(
    files: &FileCache,
    function: DigestFn,
    digest: &Digest,
    executable: bool,
    dest: &Path,
) -> std::io::Result<()> {
    files.copy_to(
        function,
        digest,
        executable,
        dest,
        hermetic_run::writing_input,
    )
}

/// The digest of the input `kind` (a file or directory) called `name`.
fn node_digest(
    digest: Option<&protos::build::bazel::remote::execution::v2::Digest>,
    kind: &str,
    name: &str,
) -> Result<Digest> {
    let digest = digest.with_context(|| format!("input {kind} {name:?} has no digest"))?;
    Digest::from_proto(digest).with_context(|| format!("input {kind} {name:?}"))
}
