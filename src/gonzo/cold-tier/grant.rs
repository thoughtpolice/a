// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Grants: access to one pack for a node without credentials, and the
//! holder that carries them out.

use std::fmt;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use async_trait::async_trait;
use blob_pack::PackId;
use bytes::Bytes;
use hmac::{Hmac, KeyInit as _, Mac as _};
use s3_client::{GetObject, PresignedClient, PresignedRequest};
use sha2::Sha256;

use crate::error::{Error, ErrorKind, Result};
use crate::s3::{collect, from_s3};
use crate::tier::{ByteRange, PartTag, RangeRead, validate_range};

/// What a grant allows.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Access {
    /// Read any range of the pack.
    Read,
    /// Create the pack, only if it does not exist.
    Create,
    /// Upload one part of a multipart upload of the pack.
    UploadPart { upload_id: String, part: u32 },
}

impl Access {
    fn name(&self) -> &'static str {
        match self {
            Access::Read => "read",
            Access::Create => "create",
            Access::UploadPart { .. } => "upload-part",
        }
    }
}

/// Access to one pack, for a node that holds no credentials, until
/// `expires_at`.
///
/// Every field is plain data, so a grant can travel in any message format.
/// Whoever holds a grant can use it, so it is a bearer credential: `Debug`
/// leaves out the presigned URL's query and the token.
#[derive(Clone, PartialEq, Eq)]
pub struct Grant {
    pub pack: PackId,
    pub access: Access,
    /// When the grant stops working, by the issuer's clock. A holder
    /// refuses to use a grant past this time by its own clock, and the
    /// issuer refuses it by its own.
    pub expires_at: SystemTime,
    pub via: Via,
}

/// How a grant reaches the pack.
#[derive(Clone, PartialEq, Eq)]
pub enum Via {
    /// Straight to S3, with a request presigned for exactly this access.
    Presigned(PresignedRequest),
    /// Through `node`, which holds the pack (a directory cold tier) and
    /// carries out the access for the holder. The node is an opaque value
    /// its owner configured, such as an iroh node ID; the token is the
    /// node's MAC over the grant, so only grants it issued work there and
    /// a grant cannot be altered.
    Node { node: Vec<u8>, token: [u8; 32] },
}

impl fmt::Debug for Grant {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Grant")
            .field("pack", &self.pack)
            .field("access", &self.access)
            .field("expires_at", &self.expires_at)
            .field("via", &self.via)
            .finish()
    }
}

impl fmt::Debug for Via {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            // PresignedRequest's own Debug leaves out the query.
            Via::Presigned(request) => f.debug_tuple("Presigned").field(request).finish(),
            Via::Node { node, .. } => f
                .debug_struct("Node")
                .field("node", &hex::encode(node))
                .field("token", &"<redacted>")
                .finish(),
        }
    }
}

/// The operations a holder carries out.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Operation {
    Read,
    Put,
    UploadPart,
}

impl Operation {
    fn name(self) -> &'static str {
        match self {
            Operation::Read => "read",
            Operation::Put => "put",
            Operation::UploadPart => "upload a part",
        }
    }
}

/// Whether `grant` allows `operation` at `now`.
pub(crate) fn admit(grant: &Grant, operation: Operation, now: SystemTime) -> Result<()> {
    let allowed = matches!(
        (operation, &grant.access),
        (Operation::Read, Access::Read)
            | (Operation::Put, Access::Create)
            | (Operation::UploadPart, Access::UploadPart { .. })
    );
    if !allowed {
        return Err(Error::new(
            ErrorKind::Refused,
            format!(
                "a {} grant of pack {} cannot {}",
                grant.access.name(),
                grant.pack,
                operation.name()
            ),
        ));
    }
    if now >= grant.expires_at {
        return Err(Error::new(
            ErrorKind::Expired,
            format!(
                "the {} grant of pack {} has expired",
                grant.access.name(),
                grant.pack
            ),
        ));
    }
    Ok(())
}

/// `now + lifetime`, in whole milliseconds, so that the time survives a
/// trip through any message format that carries milliseconds.
pub(crate) fn expiry(now: SystemTime, lifetime: Duration) -> SystemTime {
    let ms = now.duration_since(UNIX_EPOCH).unwrap_or_default() + lifetime;
    UNIX_EPOCH + Duration::from_millis(ms.as_millis() as u64)
}

/// The key a directory tier signs its grants with.
#[derive(Clone)]
pub(crate) struct GrantKey(pub [u8; 32]);

impl GrantKey {
    /// The MAC over everything a node grant says, each field framed so
    /// that no two grants encode alike.
    pub(crate) fn sign(
        &self,
        node: &[u8],
        pack: PackId,
        access: &Access,
        expires_at: SystemTime,
    ) -> [u8; 32] {
        let mut mac = Hmac::<Sha256>::new_from_slice(&self.0).expect("HMAC takes any key length");
        mac.update(b"cold-tier node grant 1\0");
        mac.update(&(node.len() as u64).to_be_bytes());
        mac.update(node);
        mac.update(pack.as_bytes());
        match access {
            Access::Read => mac.update(&[0]),
            Access::Create => mac.update(&[1]),
            Access::UploadPart { upload_id, part } => {
                mac.update(&[2]);
                mac.update(&part.to_be_bytes());
                mac.update(&(upload_id.len() as u64).to_be_bytes());
                mac.update(upload_id.as_bytes());
            }
        }
        let ms = expires_at
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as u64;
        mac.update(&ms.to_be_bytes());
        mac.finalize().into_bytes().into()
    }

    /// Whether `token` is this key's MAC over the grant, compared in
    /// constant time.
    pub(crate) fn verify(
        &self,
        node: &[u8],
        pack: PackId,
        access: &Access,
        expires_at: SystemTime,
        token: &[u8; 32],
    ) -> bool {
        let expected = self.sign(node, pack, access, expires_at);
        expected
            .iter()
            .zip(token)
            .fold(0u8, |acc, (a, b)| acc | (a ^ b))
            == 0
    }
}

/// Carries out "through node X" grants: sends the operation to the node
/// the grant names, which runs it with
/// [`DirTier::serve_put`](crate::DirTier::serve_put) and its siblings, and
/// returns the outcome. The caller supplies it; gonzo's runs over iroh,
/// and [`Loopback`](crate::Loopback) runs in process.
///
/// Errors should arrive with the kind the node reported, which
/// [`Error::new`] rebuilds. A transport failure after the request may have
/// reached the node is [`ErrorKind::OutcomeUnknown`] for `put` and
/// `upload_part`.
#[async_trait]
pub trait Proxy: Send + Sync {
    async fn put(&self, grant: &Grant, body: Bytes) -> Result<()>;
    async fn upload_part(&self, grant: &Grant, body: Bytes) -> Result<PartTag>;
    async fn read(&self, grant: &Grant, range: ByteRange) -> Result<RangeRead>;
}

/// The side of a node with no credentials: it carries out grants.
///
/// Presigned grants go straight to S3 through a [`PresignedClient`], and
/// node grants through a [`Proxy`]. Before sending anything the holder
/// checks that the grant allows the operation and has not expired by its
/// own clock, and, for a presigned grant, that the request is for exactly
/// that operation on that pack; the issuer checks again on its side.
#[derive(Clone, Default)]
pub struct Holder {
    presigned: Option<PresignedClient>,
    proxy: Option<Arc<dyn Proxy>>,
}

impl fmt::Debug for Holder {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Holder")
            .field("presigned", &self.presigned.is_some())
            .field("proxy", &self.proxy.is_some())
            .finish()
    }
}

impl Holder {
    /// A holder that can carry out no grant yet.
    pub fn new() -> Self {
        Self::default()
    }

    /// Carry out presigned grants with `client`.
    pub fn with_presigned(mut self, client: PresignedClient) -> Self {
        self.presigned = Some(client);
        self
    }

    /// Carry out node grants through `proxy`.
    pub fn with_proxy(mut self, proxy: Arc<dyn Proxy>) -> Self {
        self.proxy = Some(proxy);
        self
    }

    /// Create the pack `grant` names with `body`, through a
    /// [`Access::Create`] grant.
    ///
    /// [`ErrorKind::AlreadyExists`] means a pack is there, which may be
    /// this one if an earlier attempt took effect before failing; the
    /// leader's [`check_pack`](crate::check_pack) at commit decides.
    pub async fn put(&self, grant: &Grant, body: Bytes) -> Result<()> {
        admit(grant, Operation::Put, SystemTime::now())?;
        if body.is_empty() {
            return Err(Error::invalid("a pack is never empty"));
        }
        match &grant.via {
            Via::Presigned(request) => {
                let client = self.presigned(grant)?;
                check_request(grant, request)?;
                client
                    .put_object(request, body)
                    .await
                    .map(|_| ())
                    .map_err(|e| {
                        from_s3(
                            e,
                            &format!("presigned put of pack {}", grant.pack),
                            true,
                            true,
                        )
                    })
            }
            Via::Node { .. } => self.proxy(grant)?.put(grant, body).await,
        }
    }

    /// Upload the part `grant` names with `body`, through an
    /// [`Access::UploadPart`] grant, returning its tag for the leader to
    /// complete the upload with.
    pub async fn upload_part(&self, grant: &Grant, body: Bytes) -> Result<PartTag> {
        admit(grant, Operation::UploadPart, SystemTime::now())?;
        let Access::UploadPart { part, .. } = &grant.access else {
            unreachable!("admit checked the access");
        };
        match &grant.via {
            Via::Presigned(request) => {
                let client = self.presigned(grant)?;
                check_request(grant, request)?;
                let what = format!("presigned upload of part {part} of pack {}", grant.pack);
                let e_tag = client
                    .upload_part(request, body)
                    .await
                    .map_err(|e| from_s3(e, &what, true, true))?;
                Ok(PartTag {
                    number: *part,
                    e_tag,
                })
            }
            Via::Node { .. } => self.proxy(grant)?.upload_part(grant, body).await,
        }
    }

    /// Read `range` of the pack `grant` names, through an [`Access::Read`]
    /// grant, as [`ColdTier::read`](crate::ColdTier::read) does.
    pub async fn read(&self, grant: &Grant, range: ByteRange) -> Result<RangeRead> {
        admit(grant, Operation::Read, SystemTime::now())?;
        validate_range(&range)?;
        match &grant.via {
            Via::Presigned(request) => {
                let client = self.presigned(grant)?;
                check_request(grant, request)?;
                let what = format!("presigned read of pack {}", grant.pack);
                let options = GetObject {
                    range: Some(range),
                    ..Default::default()
                };
                let output = client
                    .get_object(request, &options)
                    .await
                    .map_err(|e| from_s3(e, &what, false, true))?;
                collect(output, &what, true).await
            }
            Via::Node { .. } => self.proxy(grant)?.read(grant, range).await,
        }
    }

    fn presigned(&self, grant: &Grant) -> Result<&PresignedClient> {
        self.presigned.as_ref().ok_or_else(|| {
            Error::new(
                ErrorKind::Refused,
                format!(
                    "the grant of pack {} is presigned, and this holder has no S3 client",
                    grant.pack
                ),
            )
        })
    }

    fn proxy(&self, grant: &Grant) -> Result<&dyn Proxy> {
        self.proxy.as_deref().ok_or_else(|| {
            Error::new(
                ErrorKind::Refused,
                format!(
                    "the grant of pack {} goes through a node, and this holder has no proxy",
                    grant.pack
                ),
            )
        })
    }
}

/// Check that a presigned request is for exactly the access its grant
/// claims, on the grant's pack, before sending it. A grant whose fields
/// were changed, say a GET relabeled as a create, is refused here rather
/// than sent as whatever its request really is.
fn check_request(grant: &Grant, request: &PresignedRequest) -> Result<()> {
    let refuse = |why: &str| {
        Error::new(
            ErrorKind::Refused,
            format!(
                "the presigned request of the {} grant of pack {} {why}",
                grant.access.name(),
                grant.pack
            ),
        )
    };
    let url = reqwest::Url::parse(&request.url).map_err(|_| refuse("has no valid URL"))?;
    let suffix = format!("/{:02x}/{}", grant.pack.shard(), grant.pack);
    if !url.path().ends_with(&suffix) {
        return Err(refuse("is for another object"));
    }
    let query = |name: &str| {
        url.query_pairs()
            .find(|(key, _)| key == name)
            .map(|(_, value)| value.into_owned())
    };
    let header = |name: &str| {
        request
            .headers
            .iter()
            .find(|(key, _)| key.eq_ignore_ascii_case(name))
            .map(|(_, value)| value.as_str())
    };
    let multipart = query("uploadId").is_some() || query("partNumber").is_some();
    match &grant.access {
        Access::Read if request.method != "GET" || multipart => Err(refuse("is not a GET")),
        Access::Create
            if request.method != "PUT" || multipart || header("if-none-match") != Some("*") =>
        {
            Err(refuse("is not a create-only PUT"))
        }
        Access::UploadPart { upload_id, part }
            if request.method != "PUT"
                || query("uploadId").as_deref() != Some(upload_id.as_str())
                || query("partNumber") != Some(part.to_string()) =>
        {
            Err(refuse("is not an UploadPart of that part"))
        }
        _ => Ok(()),
    }
}
