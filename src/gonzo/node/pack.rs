// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Packing files that have cooled, in the background.

use std::collections::HashMap;
use std::io::Read as _;
use std::sync::Weak;
use std::time::{Duration, Instant};

use anyhow::{Context as _, Result, bail};
use futures::StreamExt as _;
use tokio::sync::watch;

use blob_pack::{Entry, PackBuilder, PackId, PackMeta, StreamWriter};
use cold_tier::ColdTier as _;
use reapi_cas::{Digest, DigestFn};

use crate::{Node, blocking, key, keys};

/// The longest the packer sleeps.
const TICK: Duration = Duration::from_secs(15);

/// How long the packer waits after failing, before it tries again.
const RETRY: Duration = Duration::from_secs(5);

/// Packs being written at once.
const PACKS: usize = 4;

/// How much of a large file is read at once.
const READ: usize = 4 << 20;

/// Files looked up at once.
const BATCH: usize = 1024;

type Name = (DigestFn, Digest);

/// When the packer first saw each dirty file.
#[derive(Default)]
pub(crate) struct Ages(HashMap<Name, Instant>);

/// Pack files as they cool, until told to stop or the node is dropped.
pub(crate) async fn run(node: Weak<Node>, mut stopping: watch::Receiver<bool>) {
    let mut ages = Ages::default();
    loop {
        let Some(open) = node.upgrade() else {
            return;
        };
        let packed = open.pack_due(&mut ages, Instant::now(), &stopping).await;
        let mut pause = TICK
            .min(open.options.cool / 4)
            .max(Duration::from_millis(10));
        if let Err(e) = &packed {
            tracing::warn!("packing failed, and will be tried again: {e:#}");
            pause = RETRY;
        }
        // Not held while waiting, so that it can be dropped.
        let pressure = open.pressure.clone();
        drop(open);
        let pressed = async {
            match packed {
                Ok(()) => pressure.notified().await,
                Err(_) => std::future::pending().await,
            }
        };
        tokio::select! {
            _ = pressed => {}
            () = tokio::time::sleep(pause) => {}
            _ = stopping.wait_for(|stopping| *stopping) => return,
        }
    }
}

impl Node {
    /// Pack the files that are due.
    pub(crate) async fn pack_due(
        &self,
        ages: &mut Ages,
        now: Instant,
        stopping: &watch::Receiver<bool>,
    ) -> Result<()> {
        let dirty = self.files.dirty_files();
        let due = self.due(&dirty, ages, now);
        let mut result = Ok(());
        let mut packs = futures::stream::iter(self.groups(self.unsettled(due).await?))
            .map(|group| async move {
                if *stopping.borrow() {
                    return Ok(());
                }
                self.pack(group).await
            })
            .buffer_unordered(PACKS);
        // One that fails does not stop the rest.
        while let Some(packed) = packs.next().await {
            if packed.is_err() {
                result = packed;
            }
        }
        result
    }

    /// Those of the `dirty` files, oldest first, to pack now: all that have
    /// cooled, once they fill a pack or one has cooled for twice as long as
    /// it had to; and as many as it takes to be well below the cap.
    fn due(&self, dirty: &[Name], ages: &mut Ages, now: Instant) -> Vec<Name> {
        ages.0 = dirty
            .iter()
            .map(|name| (*name, ages.0.get(name).copied().unwrap_or(now)))
            .collect();
        let age = |name: &Name| now.saturating_duration_since(ages.0[name]);
        let cool = self.options.cool;

        let cooled: u64 = dirty
            .iter()
            .filter(|name| age(name) >= cool)
            .map(|(_, digest)| digest.size)
            .sum();
        let worth_it = cooled >= self.options.packs.target_len
            || dirty.iter().any(|name| age(name) >= cool * 2);

        let usage = self.files.usage();
        // Uploads wait past the cap, but never for less than half of it.
        let mut excess = if usage.dirty_bytes > usage.dirty_cap / 2 {
            usage.dirty_bytes - usage.dirty_cap / 4
        } else {
            0
        };
        dirty
            .iter()
            .filter(|name| {
                let pressed = excess > 0;
                excess = excess.saturating_sub(name.1.size);
                pressed || (worth_it && age(name) >= cool)
            })
            .copied()
            .collect()
    }

    /// Those of `files` the index does not have elsewhere already. The
    /// rest, which a crash kept from being marked clean, now are.
    async fn unsettled(&self, files: Vec<Name>) -> Result<Vec<Name>> {
        let mut unsettled = Vec::with_capacity(files.len());
        for batch in files.chunks(BATCH) {
            let settled = self.index.settled(&keys(batch)).await?;
            for (name, settled) in batch.iter().zip(settled) {
                if settled {
                    self.files.mark_clean(name.0, &[name.1]).await?;
                } else {
                    unsettled.push(*name);
                }
            }
        }
        Ok(unsettled)
    }

    /// Split `files` into packs: a large one gets its own.
    fn groups(&self, files: Vec<Name>) -> Vec<Vec<Name>> {
        let config = &self.options.packs;
        let (large, small): (Vec<_>, Vec<_>) = files
            .into_iter()
            .partition(|(_, digest)| config.wants_own_pack(digest.size));
        let mut groups: Vec<Vec<Name>> = large.into_iter().map(|name| vec![name]).collect();
        let (mut group, mut bytes) = (Vec::new(), 0);
        for name in small {
            if bytes + name.1.size > config.target_len && !group.is_empty() {
                groups.push(std::mem::take(&mut group));
                bytes = 0;
            }
            bytes += name.1.size;
            group.push(name);
        }
        if !group.is_empty() {
            groups.push(group);
        }
        groups
    }

    /// Write one pack, record what is in it, and mark its files clean.
    async fn pack(&self, files: Vec<Name>) -> Result<()> {
        let id = self.index.allocate_pack(self.id).await?;
        let created = u64::try_from(slatedb_utils::now_millis()).unwrap_or(0);
        let meta = PackMeta::new(id, created);
        let large = files.len() == 1 && self.options.packs.wants_own_pack(files[0].1.size);
        let written = if large {
            self.write_large(meta, files[0]).await
        } else {
            self.write_small(meta, files).await
        };
        let Some((bytes, entries)) = written.with_context(|| format!("writing pack {id}"))? else {
            return Ok(());
        };
        self.commit(id, bytes, entries).await
    }

    async fn commit(&self, id: PackId, bytes: u64, entries: Vec<Entry>) -> Result<()> {
        let mut packed: HashMap<DigestFn, Vec<Digest>> = HashMap::new();
        let mut blob_bytes = 0;
        for entry in &entries {
            let (function, digest) = crate::unkey(&entry.digest);
            packed.entry(function).or_default().push(digest);
            blob_bytes += digest.size;
        }
        let blobs = entries.len();
        // Durable once this returns, which the only copies wait for.
        self.index.commit_pack(id, bytes, entries).await?;
        for (function, digests) in packed {
            self.files.mark_clean(function, &digests).await?;
        }
        tracing::info!(pack = %id, blobs, blob_bytes, pack_bytes = bytes, "wrote a pack");
        Ok(())
    }

    /// Write a pack of small files, leaving out any that are damaged.
    /// Returns its length and entries, or `None` if nothing was left.
    async fn write_small(
        &self,
        meta: PackMeta,
        files: Vec<Name>,
    ) -> Result<Option<(u64, Vec<Entry>)>> {
        let (cache, config) = (self.files.clone(), self.options.packs.clone());
        let (pack, damaged) = blocking(move || {
            let mut builder = PackBuilder::new(meta, config)?;
            let mut damaged = Vec::new();
            let mut data = Vec::new();
            for (function, digest) in files {
                let mut file = match cache.open_file(function, &digest) {
                    Ok(file) => file,
                    // Discarded since it was listed.
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                    Err(e) => return Err(e.into()),
                };
                data.clear();
                file.read_to_end(&mut data)?;
                if function.digest(&data) != digest {
                    damaged.push((function, digest));
                    continue;
                }
                builder.add(key(function, &digest), &data)?;
            }
            let pack = (!builder.is_empty()).then(|| builder.finish());
            Ok((pack, damaged))
        })
        .await?;
        for name in damaged {
            self.drop_damaged(name).await?;
        }
        let Some(pack) = pack else {
            return Ok(None);
        };
        let len = pack.bytes.len() as u64;
        self.cold.put(meta.id, pack.bytes).await?;
        Ok(Some((len, pack.entries)))
    }

    /// Write a pack of one large file, a part at a time.
    async fn write_large(&self, meta: PackMeta, name: Name) -> Result<Option<(u64, Vec<Entry>)>> {
        let file = match self.files.open_file(name.0, &name.1) {
            Ok(file) => file,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e.into()),
        };
        let upload = self.cold.create_upload(meta.id).await?;
        let written = self.write_parts(meta, name, file, &upload).await;
        if !matches!(written, Ok(Some(_)))
            && let Err(e) = self.cold.abort_upload(&upload).await
        {
            tracing::warn!(pack = %meta.id, "abandoning a pack failed: {e}");
        }
        if let Ok(None) = written {
            self.drop_damaged(name).await?;
        }
        written
    }

    /// Returns `None` if the file is damaged.
    async fn write_parts(
        &self,
        meta: PackMeta,
        (function, digest): Name,
        file: std::fs::File,
        upload: &cold_tier::Upload,
    ) -> Result<Option<(u64, Vec<Entry>)>> {
        let writer = StreamWriter::new(meta, key(function, &digest), &self.options.packs)?;
        let mut state = (file, writer, function.hasher());
        let mut tags = Vec::new();
        let mut left = digest.size;
        while left > 0 {
            let len = left.min(READ as u64) as usize;
            let parts;
            (state, parts) = blocking(move || {
                let (mut file, mut writer, mut hasher) = state;
                let mut data = vec![0; len];
                file.read_exact(&mut data)?;
                hasher.update(&data);
                writer.write(&data)?;
                let parts: Vec<_> = std::iter::from_fn(|| writer.next_part()).collect();
                Ok(((file, writer, hasher), parts))
            })
            .await?;
            for part in parts {
                tags.push(
                    self.cold
                        .upload_part(upload, part.number, part.bytes)
                        .await?,
                );
            }
            left -= len as u64;
        }
        let (_, writer, hasher) = state;
        if hasher.finish() != digest {
            return Ok(None);
        }
        let finished = blocking(move || Ok(writer.finish()?)).await?;
        for part in finished.parts {
            tags.push(
                self.cold
                    .upload_part(upload, part.number, part.bytes)
                    .await?,
            );
        }
        if tags.len() != finished.part_count as usize {
            bail!("{} parts of {}", tags.len(), finished.part_count);
        }
        self.cold
            .complete_upload(upload, &tags, finished.pack_len)
            .await?;
        Ok(Some((finished.pack_len, vec![finished.entry])))
    }

    /// Forget a file that turned out not to be its blob, so that the blob
    /// is made again.
    async fn drop_damaged(&self, (function, digest): Name) -> Result<()> {
        tracing::error!(%digest, "a file is not its blob any more; dropping it");
        self.index
            .disown(self.id, vec![key(function, &digest)])
            .await?;
        self.files.discard(function, &digest).await?;
        Ok(())
    }

    #[cfg(test)]
    pub(crate) async fn pack_all(&self) -> Result<()> {
        let files = self.unsettled(self.files.dirty_files()).await?;
        for group in self.groups(files) {
            self.pack(group).await?;
        }
        Ok(())
    }
}
