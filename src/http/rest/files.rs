use super::common::{IDEMPOTENCY_KEY_DOC, ReadErrors, WriteErrors, now, path_id, reply, write};
use crate::{
    app::archive_check::ArchiveCheck,
    app::files as app,
    domain::{
        error::{Code, FieldError},
        file::{self, Sha256},
        ids::Uuid,
        time as wire_time,
    },
    http::{
        AppState, IdempotentReply, auth::Authed, extract::IdempotencyKey, extract::Json,
        problem::ApiError,
    },
    storage::{self, Storage, UploadFault},
    store::files::{self, FileRow},
};
use axum::{
    body::Body,
    extract::{Path, State},
    http::{HeaderMap, HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
};
use futures_util::StreamExt;
use serde::Serialize;
use serde_json::json;
use std::sync::{Arc, Mutex};
use utoipa::ToSchema;
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(upload_file, get_file))
        .routes(routes!(get_file_content))
}

#[derive(Debug, Serialize, ToSchema)]
pub struct FileOut {
    /// Always `file`.
    pub kind: &'static str,
    pub floor_id: String,
    /// The SHA-256 of the content, 64 lowercase hexadecimal characters: the File's identity on its Floor.
    pub sha256: String,
    /// In bytes.
    pub size: i64,
    pub media_type: String,
    pub created_at: String,
}

impl From<FileRow> for FileOut {
    fn from(r: FileRow) -> Self {
        FileOut {
            kind: "file",
            floor_id: r.floor_id.to_string(),
            sha256: r.sha256,
            size: r.size,
            media_type: r.media_type,
            created_at: wire_time::format(r.created_at),
        }
    }
}

#[derive(ToSchema)]
#[schema(value_type = String, format = Binary)]
#[allow(dead_code)]
pub struct Blob(Vec<u8>);

fn storage_of(state: &AppState) -> Result<Arc<Storage>, ApiError> {
    state
        .storage
        .clone()
        .ok_or_else(|| ApiError::unavailable("File storage is not configured on this Instance."))
}

fn parse_path(floor: &str, sha: &str) -> Result<(Uuid, Sha256), ApiError> {
    Ok((
        path_id(floor)?,
        Sha256::parse(sha).ok_or_else(ApiError::not_found)?,
    ))
}

fn content_length(headers: &HeaderMap, max: u64) -> Result<u64, ApiError> {
    let n = headers
        .get(header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.parse::<u64>().ok())
        .ok_or_else(|| ApiError::field(FieldError::required("Content-Length", "Content-Length")))?;
    if n > max {
        return Err(ApiError::new(
            Code::PayloadTooLarge,
            format!("A File is at most {max} bytes (MATARA_FILE_MAX_BYTES)."),
        ));
    }
    Ok(n)
}

fn fault_error(f: UploadFault, sha: &Sha256) -> ApiError {
    match f {
        UploadFault::Mismatch => ApiError::field(FieldError::invalid_format(
            "sha256",
            format!("The content does not hash to {sha}."),
        )),
        UploadFault::TooLong | UploadFault::TooShort => {
            ApiError::new(Code::InvalidBody, "The body does not match Content-Length.")
        }
        UploadFault::Read => {
            ApiError::new(Code::InvalidBody, "The request body could not be read.")
        }
    }
}

/// Upload a File to a Floor.
///
/// The body is the content, sent with `Content-Length` and `Content-Type` (default `application/octet-stream`),
/// at most `MATARA_FILE_MAX_BYTES` (100 MiB by default). Matara streams it to the storage bucket and stores it only
/// when its SHA-256 is the one in the path (else 422 at `sha256`). As the content streams through, Matara also
/// reads it as a Skill archive and keeps the result with the File, so `createSkill` needs no second read. Uploading content the Floor already has is not
/// an error: it answers 200 with the File as it was first uploaded, its media type included. Members and higher
/// (scope `work` or `floors:write`) upload to any Floor; a Station Worker (scope `work`) to the Floor of its own
/// Revision only. Without storage configured the answer is 503.
#[utoipa::path(
    put, path = "/floors/{floor_id}/files/{sha256}", tag = "files", operation_id = "uploadFile",
    security(("bearer" = [])),
    params(("floor_id" = String, Path, description = "Floor id"),
           ("sha256" = String, Path, description = "SHA-256 of the content, lowercase hex"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body(content = Blob, content_type = "*/*", description = "The content of the File"),
    responses(
        (status = 201, description = "The File stored", body = FileOut),
        (status = 200, description = "The Floor already had this content: the File as first uploaded", body = FileOut),
        (status = 503, description = "File storage is not configured or not reachable", body = super::common::ProblemDoc, content_type = "application/problem+json"),
        WriteErrors
    )
)]
pub async fn upload_file(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path((floor, sha)): Path<(String, String)>,
    headers: HeaderMap,
    body: Body,
) -> Result<IdempotentReply, ApiError> {
    let (floor_id, sha) = parse_path(&floor, &sha)?;
    let store = storage_of(&state)?;
    let size = content_length(&headers, state.config.file_max_bytes)?;
    let media_type = file::media_type(
        headers
            .get(header::CONTENT_TYPE)
            .map(|v| v.to_str().unwrap_or("\u{7f}")),
    )
    .map_err(|d| ApiError::field(FieldError::invalid_format("Content-Type", d)))?;
    let known = {
        let mut conn = state.pool.acquire().await?;
        app::upload_gate(&mut conn, &p, floor_id).await?;
        files::get(&mut conn, floor_id, sha.as_str()).await?
    };
    let fault = Arc::new(Mutex::new(None));
    let check = ArchiveCheck::start();
    let stream = check.tee(Box::pin(storage::verifying(
        body.into_data_stream(),
        size,
        sha.as_str(),
        fault.clone(),
    )));
    let sent = if known.is_some() {
        let mut stream = Box::pin(stream);
        while let Some(chunk) = stream.next().await {
            if chunk.is_err() {
                break;
            }
        }
        Ok(())
    } else {
        store
            .put(
                &storage::object_key(sha.as_str()),
                sha.as_str(),
                size,
                &media_type,
                stream,
            )
            .await
    };
    let check = check.finish().await;
    if let Some(f) = *fault.lock().map_err(|_| ApiError::internal())? {
        return Err(fault_error(f, &sha));
    }
    if let Err(e) = sent {
        tracing::error!(error = %e, "storing a File failed");
        return Err(ApiError::unavailable("File storage is not reachable."));
    }
    let principal = p.clone();
    let sha_s = sha.as_str().to_owned();
    let size_i = i64::try_from(size).map_err(|_| ApiError::internal())?;
    let mt = media_type.clone();
    write(
        &state,
        &p,
        key,
        "PUT",
        &format!("/floors/{floor_id}/files/{sha_s}"),
        &json!({"size": size, "media_type": media_type}),
        move |conn| {
            let (principal, sha_s, mt, check) =
                (principal.clone(), sha_s.clone(), mt.clone(), check.clone());
            Box::pin(async move {
                let u = app::Upload {
                    floor_id,
                    sha256: &sha_s,
                    size: size_i,
                    media_type: &mt,
                    check: &check,
                };
                let (row, created) = app::record(conn, &principal, &u, now()).await?;
                reply(if created { 201 } else { 200 }, &FileOut::from(row))
            })
        },
    )
    .await
}

/// A File's size and media type.
///
/// Readable by an admin or the Owner (scope `read`), and by whoever may read something that references the File:
/// an Attachment of a Work Item they may read, or, for a Station Worker, a Skill its own Station uses. Otherwise
/// 404.
#[utoipa::path(
    get, path = "/floors/{floor_id}/files/{sha256}", tag = "files", operation_id = "getFile",
    security(("bearer" = [])),
    params(("floor_id" = String, Path, description = "Floor id"),
           ("sha256" = String, Path, description = "SHA-256 of the content, lowercase hex")),
    responses((status = 200, description = "The File", body = FileOut), ReadErrors)
)]
pub async fn get_file(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path((floor, sha)): Path<(String, String)>,
) -> Result<Json<FileOut>, ApiError> {
    let (floor_id, sha) = parse_path(&floor, &sha)?;
    let mut conn = state.pool.acquire().await?;
    Ok(Json(
        app::readable(&mut conn, &p, floor_id, sha.as_str())
            .await?
            .into(),
    ))
}

/// Download a File's content.
///
/// The same readers as `getFile`. The answer carries the File's media type, `ETag` (the quoted sha256),
/// `Content-Disposition: attachment` and `X-Content-Type-Options: nosniff`; `If-None-Match` with that ETag is 304.
/// Without storage configured the answer is 503.
#[utoipa::path(
    get, path = "/floors/{floor_id}/files/{sha256}/content", tag = "files", operation_id = "getFileContent",
    security(("bearer" = [])),
    params(("floor_id" = String, Path, description = "Floor id"),
           ("sha256" = String, Path, description = "SHA-256 of the content, lowercase hex")),
    responses(
        (status = 200, description = "The content, with the File's media type", body = Blob, content_type = "*/*"),
        (status = 304, description = "Not modified: the ETag matches"),
        (status = 503, description = "File storage is not configured or not reachable", body = super::common::ProblemDoc, content_type = "application/problem+json"),
        ReadErrors
    )
)]
pub async fn get_file_content(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path((floor, sha)): Path<(String, String)>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    let (floor_id, sha) = parse_path(&floor, &sha)?;
    let store = storage_of(&state)?;
    let row = {
        let mut conn = state.pool.acquire().await?;
        app::readable(&mut conn, &p, floor_id, sha.as_str()).await?
    };
    let etag = format!("\"{sha}\"");
    let fixed = |resp: &mut Response| {
        let h = resp.headers_mut();
        for (k, v) in [
            (header::ETAG, etag.as_str()),
            (
                header::CACHE_CONTROL,
                "private, max-age=31536000, immutable",
            ),
            (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
            (header::CONTENT_SECURITY_POLICY, "sandbox"),
        ] {
            if let Ok(v) = HeaderValue::from_str(v) {
                h.insert(k, v);
            }
        }
    };
    let matches = headers
        .get(header::IF_NONE_MATCH)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.split(',').any(|t| t.trim() == etag || t.trim() == "*"));
    if matches {
        let mut resp = StatusCode::NOT_MODIFIED.into_response();
        fixed(&mut resp);
        return Ok(resp);
    }
    let object = store
        .get(&storage::object_key(sha.as_str()))
        .await
        .map_err(|e| {
            tracing::error!(error = %e, "reading a File failed");
            ApiError::unavailable("File storage is not reachable.")
        })?
        .ok_or_else(|| {
            tracing::error!(floor_id = %floor_id, sha256 = %sha, "a File's object is missing from the bucket");
            ApiError::internal()
        })?;
    if object
        .size
        .is_some_and(|s| i64::try_from(s).ok() != Some(row.size))
    {
        tracing::error!(sha256 = %sha, "a File's object has another size than recorded");
        return Err(ApiError::internal());
    }
    let mut resp = Response::new(Body::from_stream(object.body));
    fixed(&mut resp);
    let h = resp.headers_mut();
    if let Ok(v) = HeaderValue::from_str(&row.media_type) {
        h.insert(header::CONTENT_TYPE, v);
    }
    h.insert(header::CONTENT_LENGTH, HeaderValue::from(row.size));
    h.insert(
        header::CONTENT_DISPOSITION,
        HeaderValue::from_static("attachment"),
    );
    Ok(resp)
}
