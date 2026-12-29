// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! A node as the store of a worker on its machine.

use std::collections::HashMap;
use std::path::PathBuf;

use anyhow::Result;
use async_trait::async_trait;
use bytes::Bytes;

use reapi_cas::{Digest, DigestFn};
use reapi_exec::{Blob, Blobs};
use storage::BlobStream;

use crate::Node;
use crate::take::Source;

#[async_trait]
impl Blobs for Node {
    async fn read_blobs(
        &self,
        function: DigestFn,
        digests: &[Digest],
    ) -> Result<HashMap<Digest, Bytes>> {
        let (blobs, missing) = self.read_all(function, digests).await?;
        if !missing.is_empty() {
            return Err(reapi_client::Error::Missing(missing).into());
        }
        Ok(blobs)
    }

    async fn read_to_files(&self, function: DigestFn, blobs: Vec<(Digest, PathBuf)>) -> Result<()> {
        self.read_files(function, blobs).await
    }

    async fn find_missing(&self, function: DigestFn, digests: &[Digest]) -> Result<Vec<Digest>> {
        self.hot.find_missing(function, digests).await
    }

    async fn write_blobs(&self, function: DigestFn, blobs: Vec<(Digest, Blob)>) -> Result<()> {
        let blobs = blobs.into_iter().map(|(d, blob)| (d, Source::from(blob)));
        self.hot.take(function, blobs.collect()).await?;
        Ok(())
    }
}

#[async_trait]
impl peer::Holder for Node {
    /// Whatever can be read from here, from other nodes too: one node may
    /// not reach another that this one does.
    async fn open(&self, function: DigestFn, digest: &Digest) -> Result<Option<BlobStream>> {
        let found = self.find(function, digest).await?;
        Ok(found.map(|found| crate::read::stream(found, digest.size, 0)))
    }
}
