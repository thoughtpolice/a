// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The S3 backend, over s3-client.

use std::time::{Duration, SystemTime};

use async_trait::async_trait;
use blob_pack::PackId;
use bytes::Bytes;
use futures::TryStreamExt as _;
use s3_client::{
    Client, GetObject, GetObjectOutput, ListObjects, ObjectAttributes, PutObject, WriteCondition,
};

use crate::error::{Error, ErrorKind, Result};
use crate::grant::{Access, Grant, Via};
use crate::layout::{KeyKind, Layout};
use crate::tier::{
    ByteRange, ColdTier, Listed, Listing, PackStat, PartTag, RangeRead, Unlisted, Upload,
    validate_lifetime, validate_part_number, validate_parts, validate_range,
};

/// The content type packs are stored with.
pub const CONTENT_TYPE: &str = "application/x-gzpack";

/// The user metadata key that holds an upload's token.
const TOKEN_METADATA: &str = "cold-tier-upload";

/// Packs in an S3 bucket, through a [`Client`] that holds credentials.
///
/// Puts are `PutObject` with `If-None-Match: *`, and multipart uploads
/// complete with the same condition, so a pack is never replaced. The
/// client retries transient failures and reconciles a write whose retry
/// finds the earlier attempt applied: a create-only put compares the
/// stored bytes, and a completion the size and the upload's token. What
/// still fails after its retries is [`ErrorKind::OutcomeUnknown`] for a
/// write and [`ErrorKind::Unavailable`] for a read.
#[derive(Clone, Debug)]
pub struct S3Tier {
    client: Client,
    layout: Layout,
}

impl S3Tier {
    pub fn new(client: Client, layout: Layout) -> Self {
        S3Tier { client, layout }
    }

    pub fn client(&self) -> &Client {
        &self.client
    }

    fn key(&self, id: PackId) -> String {
        self.layout.key(id)
    }

    fn upload_key(&self, upload: &Upload) -> String {
        self.key(upload.pack)
    }
}

/// The options of every pack write: create only, as a pack.
fn create_options() -> PutObject {
    PutObject {
        condition: WriteCondition::Absent,
        attributes: ObjectAttributes {
            content_type: Some(CONTENT_TYPE.to_string()),
            ..Default::default()
        },
        tagging: None,
    }
}

/// The attributes of a multipart upload, which carry its token.
fn upload_attributes(token: &str) -> ObjectAttributes {
    ObjectAttributes {
        content_type: Some(CONTENT_TYPE.to_string()),
        metadata: [(TOKEN_METADATA.to_string(), token.to_string())].into(),
        ..Default::default()
    }
}

#[async_trait]
impl ColdTier for S3Tier {
    fn layout(&self) -> &Layout {
        &self.layout
    }

    async fn put(&self, id: PackId, bytes: Bytes) -> Result<()> {
        if bytes.is_empty() {
            return Err(Error::invalid("a pack is never empty"));
        }
        self.client
            .put_object(&self.key(id), bytes, &create_options())
            .await
            .map(|_| ())
            .map_err(|e| from_s3(e, &format!("put of pack {id}"), true, false))
    }

    async fn read(&self, id: PackId, range: ByteRange) -> Result<RangeRead> {
        validate_range(&range)?;
        let what = format!("read of pack {id}");
        let options = GetObject {
            range: Some(range),
            ..Default::default()
        };
        let output = self
            .client
            .get_object(&self.key(id), &options)
            .await
            .map_err(|e| from_s3(e, &what, false, false))?;
        collect(output, &what, false).await
    }

    async fn stat(&self, id: PackId) -> Result<Option<PackStat>> {
        match self
            .client
            .head_object(&self.key(id), &GetObject::default())
            .await
        {
            Ok(output) => Ok(Some(PackStat {
                len: output.info.size,
                modified: output.info.last_modified.map(SystemTime::from),
            })),
            Err(e) if e.kind() == s3_client::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(from_s3(e, &format!("stat of pack {id}"), false, false)),
        }
    }

    async fn list_shard(&self, shard: u8) -> Result<Listing> {
        let what = format!("listing of shard {shard:02x}");
        let options = ListObjects {
            prefix: Some(self.layout.shard_prefix(shard)),
            ..Default::default()
        };
        let mut pages = self.client.list_pages(options);
        let mut listing = Listing::default();
        while let Some(page) = pages
            .try_next()
            .await
            .map_err(|e| from_s3(e, &what, false, false))?
        {
            for object in page.objects {
                let modified = object.last_modified.map(SystemTime::from);
                match self.layout.classify(&object.key) {
                    KeyKind::Pack(id) => listing.packs.push(Listed {
                        id,
                        len: object.size,
                        modified,
                    }),
                    kind => listing.other.push(Unlisted {
                        key: object.key,
                        len: object.size,
                        modified,
                        temporary: kind == KeyKind::Temporary,
                    }),
                }
            }
        }
        Ok(listing)
    }

    async fn delete(&self, id: PackId) -> Result<()> {
        self.client
            .delete_object(&self.key(id))
            .await
            .map_err(|e| from_s3(e, &format!("delete of pack {id}"), true, false))
    }

    async fn create_upload(&self, id: PackId) -> Result<Upload> {
        let token = hex::encode(rand::random::<[u8; 16]>());
        let options = PutObject {
            attributes: upload_attributes(&token),
            ..Default::default()
        };
        let upload_id = self
            .client
            .create_multipart_upload(&self.key(id), &options)
            .await
            .map_err(|e| from_s3(e, &format!("creating an upload of pack {id}"), true, false))?;
        Ok(Upload {
            pack: id,
            upload_id,
            token,
        })
    }

    async fn upload_part(&self, upload: &Upload, number: u32, body: Bytes) -> Result<PartTag> {
        validate_part_number(number)?;
        let what = format!("upload of part {number} of pack {}", upload.pack);
        let e_tag = self
            .client
            .upload_part(
                &self.upload_key(upload),
                &upload.upload_id,
                number as usize,
                body,
            )
            .await
            .map_err(|e| from_s3(e, &what, true, false))?;
        Ok(PartTag { number, e_tag })
    }

    async fn complete_upload(&self, upload: &Upload, parts: &[PartTag], len: u64) -> Result<()> {
        validate_parts(parts)?;
        let what = format!("completing the upload of pack {}", upload.pack);
        let e_tags = parts.iter().map(|part| part.e_tag.clone()).collect();
        self.client
            .complete_multipart_upload_if(
                &self.upload_key(upload),
                &upload.upload_id,
                e_tags,
                len,
                &upload_attributes(&upload.token),
                &WriteCondition::Absent,
            )
            .await
            .map(|_| ())
            .map_err(|e| from_s3(e, &what, true, false))
    }

    async fn abort_upload(&self, upload: &Upload) -> Result<()> {
        match self
            .client
            .abort_multipart_upload(&self.upload_key(upload), &upload.upload_id)
            .await
        {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == s3_client::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(from_s3(
                e,
                &format!("aborting the upload of pack {}", upload.pack),
                true,
                false,
            )),
        }
    }

    fn grant(&self, id: PackId, access: Access, lifetime: Duration) -> Result<Grant> {
        validate_lifetime(lifetime)?;
        let key = self.key(id);
        let request = match &access {
            Access::Read => self.client.presign_get_object(&key, lifetime),
            Access::Create => self
                .client
                .presign_put_object(&key, &create_options(), lifetime),
            Access::UploadPart { upload_id, part } => {
                validate_part_number(*part)?;
                self.client
                    .presign_upload_part(&key, upload_id, *part as usize, lifetime)
            }
        }
        .map_err(|e| {
            Error::new(
                ErrorKind::Invalid,
                format!("presigning a grant of pack {id}"),
            )
            .with_source(e)
        })?;
        Ok(Grant {
            pack: id,
            access,
            expires_at: SystemTime::from(request.expires_at),
            via: Via::Presigned(request),
        })
    }
}

/// Collect a `GetObject` body into a [`RangeRead`], failing on a body
/// shorter or longer than its range.
pub(crate) async fn collect(
    output: GetObjectOutput,
    what: &str,
    presigned: bool,
) -> Result<RangeRead> {
    let range = output.range.clone();
    let pack_len = output.info.size;
    let bytes = output
        .bytes()
        .await
        .map_err(|e| from_s3(e, what, false, presigned))?;
    if bytes.len() as u64 != range.end - range.start {
        return Err(Error::new(
            ErrorKind::Unavailable,
            format!(
                "{what}: asked for {} bytes and got {}",
                range.end - range.start,
                bytes.len()
            ),
        ));
    }
    Ok(RangeRead {
        bytes,
        range,
        pack_len,
    })
}

/// An s3-client error as a cold-tier error of the same meaning.
///
/// `write` says whether the request was a write, whose transient failures
/// leave the outcome unknown; a read's leave nothing changed. A presigned
/// request's error keeps only its status, S3 error code and redacted URL,
/// never the body or the source, which could quote what the URL grants.
pub(crate) fn from_s3(error: s3_client::Error, what: &str, write: bool, presigned: bool) -> Error {
    use s3_client::ErrorKind as S3;
    let transient = if write {
        ErrorKind::OutcomeUnknown
    } else {
        ErrorKind::Unavailable
    };
    let status = error.http_status().map(|s| s.as_u16());
    let kind = match error.kind() {
        S3::NotFound => ErrorKind::NotFound,
        S3::PreconditionFailed => ErrorKind::AlreadyExists,
        S3::PermissionDenied | S3::Unauthenticated if says_expired(&error) => ErrorKind::Expired,
        S3::PermissionDenied | S3::Unauthenticated => ErrorKind::Refused,
        S3::Conflict => transient,
        _ => match status {
            Some(416) => ErrorKind::InvalidRange,
            Some(408 | 429 | 500..=599) => transient,
            // EntityTooSmall, InvalidPart, InvalidPartOrder, MalformedXML.
            Some(400) => ErrorKind::Invalid,
            Some(_) => ErrorKind::Other,
            // The request never got an answer, its body broke off, or the
            // answer was malformed; this crate checks arguments first.
            None => transient,
        },
    };
    if !presigned {
        return Error::new(kind, what.to_string()).with_source(error);
    }
    let detail = match &error {
        s3_client::Error::Status {
            status, url, body, ..
        } => match s3_code(body) {
            Some(code) => format!("HTTP {status} ({code}) from {url}"),
            None => format!("HTTP {status} from {url}"),
        },
        s3_client::Error::Transport {
            url,
            attempts,
            source,
        } => format!("{url} failed after {attempts} attempt(s): {source}"),
        s3_client::Error::Body { url, source } => {
            format!("the response body from {url} broke off: {source}")
        }
        s3_client::Error::Invalid { message, .. } => message.clone(),
        _ => kind.to_string(),
    };
    Error::new(kind, format!("{what}: {detail}"))
}

/// Whether an S3 refusal says the request expired, as S3 and s3s word it
/// ("Request has expired") or for an expired session token.
fn says_expired(error: &s3_client::Error) -> bool {
    match error {
        s3_client::Error::Status { body, .. } => body.to_ascii_lowercase().contains("expired"),
        _ => false,
    }
}

/// The `<Code>` of an S3 error body.
fn s3_code(body: &str) -> Option<&str> {
    let start = body.find("<Code>")? + "<Code>".len();
    let len = body[start..].find("</Code>")?;
    let code = &body[start..start + len];
    code.chars()
        .all(|c| c.is_ascii_alphanumeric())
        .then_some(code)
}
