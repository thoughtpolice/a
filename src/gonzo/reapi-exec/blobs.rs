// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Where a worker's inputs come from and its outputs go.

use std::collections::HashMap;
use std::path::PathBuf;

use anyhow::Result;
use async_trait::async_trait;
use bytes::Bytes;

use reapi_cas::{Digest, DigestFn};
use reapi_client::{Blob, Cas};

/// The blobs a worker reads and writes: a [`Cas`], or a store on the
/// worker's own machine.
///
/// Reads fail with [`reapi_client::Error::Missing`], naming every blob that
/// is not there, which [`missing`](crate::missing) looks for.
#[async_trait]
pub trait Blobs: Send + Sync {
    /// Read blobs into memory.
    async fn read_blobs(
        &self,
        function: DigestFn,
        digests: &[Digest],
    ) -> Result<HashMap<Digest, Bytes>>;

    /// Read each blob into a new file at its path, checked. Files already
    /// written when this fails are the caller's to remove.
    async fn read_to_files(&self, function: DigestFn, blobs: Vec<(Digest, PathBuf)>) -> Result<()>;

    /// Which of `digests` are not there.
    async fn find_missing(&self, function: DigestFn, digests: &[Digest]) -> Result<Vec<Digest>>;

    /// Store blobs. Files are given away: a store on this machine may move
    /// them rather than copy them.
    async fn write_blobs(&self, function: DigestFn, blobs: Vec<(Digest, Blob)>) -> Result<()>;
}

#[async_trait]
impl Blobs for Cas {
    async fn read_blobs(
        &self,
        function: DigestFn,
        digests: &[Digest],
    ) -> Result<HashMap<Digest, Bytes>> {
        Ok(Cas::read_blobs(self, function, digests).await?)
    }

    async fn read_to_files(&self, function: DigestFn, blobs: Vec<(Digest, PathBuf)>) -> Result<()> {
        Ok(Cas::read_to_files(self, function, blobs).await?)
    }

    async fn find_missing(&self, function: DigestFn, digests: &[Digest]) -> Result<Vec<Digest>> {
        Ok(Cas::find_missing(self, function, digests).await?)
    }

    async fn write_blobs(&self, function: DigestFn, blobs: Vec<(Digest, Blob)>) -> Result<()> {
        Ok(Cas::write_blobs(self, function, blobs).await?)
    }
}
