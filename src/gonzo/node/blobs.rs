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

use crate::take::Source;
use crate::{Node, key};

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
        let names: Vec<_> = digests.iter().map(|digest| key(function, digest)).collect();
        let found = self.index.locate(&names).await?;
        Ok(digests
            .iter()
            .zip(found)
            .filter(|(digest, blob)| {
                digest.size > 0 && !self.readable(function, digest, blob.as_ref())
            })
            .map(|(digest, _)| *digest)
            .collect())
    }

    async fn write_blobs(&self, function: DigestFn, blobs: Vec<(Digest, Blob)>) -> Result<()> {
        let blobs = blobs
            .into_iter()
            .map(|(digest, blob)| {
                let source = match blob {
                    Blob::File(path) => Source::File(path),
                    Blob::Memory(data) => Source::Memory(data),
                };
                (digest, source)
            })
            .collect();
        self.take(function, blobs).await?;
        Ok(())
    }
}
