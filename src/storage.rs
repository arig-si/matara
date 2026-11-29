use crate::{config::StorageConfig, domain::file::hex};
use bytes::Bytes;
use futures_util::{Stream, StreamExt, TryStreamExt};
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};
use std::{
    io,
    sync::{Arc, Mutex},
};
use time::{OffsetDateTime, macros::format_description};

pub const EMPTY_SHA256: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

#[derive(Debug, thiserror::Error)]
pub enum StorageError {
    #[error("storage request failed: {0}")]
    Request(String),
    #[error("storage answered {status}: {body}")]
    Status { status: u16, body: String },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UploadFault {
    Mismatch,
    TooLong,
    TooShort,
    Read,
}

pub struct Object {
    pub size: Option<u64>,
    pub body: std::pin::Pin<Box<dyn Stream<Item = Result<Bytes, io::Error>> + Send>>,
}

pub struct Storage {
    config: StorageConfig,
    host: String,
    http: reqwest::Client,
}

pub struct Credentials<'a> {
    pub access_key_id: &'a str,
    pub secret_access_key: &'a str,
    pub region: &'a str,
}

pub struct SignInput<'a> {
    pub method: &'a str,
    pub path: &'a str,
    pub headers: &'a [(&'a str, &'a str)],
    pub payload_sha256: &'a str,
    pub amz_date: &'a str,
}

fn hmac(key: &[u8], data: &[u8]) -> Vec<u8> {
    let mut m = Hmac::<Sha256>::new_from_slice(key).expect("HMAC takes a key of any length");
    m.update(data);
    m.finalize().into_bytes().to_vec()
}

pub fn uri_encode_path(path: &str) -> String {
    let mut out = String::with_capacity(path.len());
    for b in path.bytes() {
        if b.is_ascii_alphanumeric() || b"-_.~/".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

pub fn authorization(c: &Credentials<'_>, i: &SignInput<'_>) -> String {
    let mut headers: Vec<(String, String)> = i
        .headers
        .iter()
        .map(|(k, v)| (k.to_ascii_lowercase(), v.trim().to_owned()))
        .collect();
    headers.sort();
    let canonical_headers: String = headers.iter().map(|(k, v)| format!("{k}:{v}\n")).collect();
    let signed: Vec<&str> = headers.iter().map(|(k, _)| k.as_str()).collect();
    let signed = signed.join(";");
    let canonical = format!(
        "{}\n{}\n\n{canonical_headers}\n{signed}\n{}",
        i.method,
        uri_encode_path(i.path),
        i.payload_sha256
    );
    let day = &i.amz_date[..8];
    let scope = format!("{day}/{}/s3/aws4_request", c.region);
    let to_sign = format!(
        "AWS4-HMAC-SHA256\n{}\n{scope}\n{}",
        i.amz_date,
        hex(&Sha256::digest(canonical.as_bytes()))
    );
    let k_date = hmac(
        format!("AWS4{}", c.secret_access_key).as_bytes(),
        day.as_bytes(),
    );
    let k_region = hmac(&k_date, c.region.as_bytes());
    let k_service = hmac(&k_region, b"s3");
    let k_signing = hmac(&k_service, b"aws4_request");
    let signature = hex(&hmac(&k_signing, to_sign.as_bytes()));
    format!(
        "AWS4-HMAC-SHA256 Credential={}/{scope}, SignedHeaders={signed}, Signature={signature}",
        c.access_key_id
    )
}

fn amz_date(at: OffsetDateTime) -> String {
    at.format(format_description!(
        "[year][month][day]T[hour][minute][second]Z"
    ))
    .expect("a UTC time formats")
}

pub fn object_key(sha256: &str) -> String {
    format!("sha256/{sha256}")
}

struct Verify<S> {
    inner: S,
    hasher: Sha256,
    seen: u64,
    expected_size: u64,
    expected_sha256: String,
    held: Option<Bytes>,
    fault: Arc<Mutex<Option<UploadFault>>>,
    done: bool,
}

impl<S> Verify<S> {
    fn fail(&mut self, f: UploadFault) -> Option<Result<Bytes, io::Error>> {
        self.done = true;
        if let Ok(mut slot) = self.fault.lock() {
            slot.get_or_insert(f);
        }
        Some(Err(io::Error::other(format!("{f:?}"))))
    }
}

pub fn verifying<S, E>(
    inner: S,
    expected_size: u64,
    expected_sha256: &str,
    fault: Arc<Mutex<Option<UploadFault>>>,
) -> impl Stream<Item = Result<Bytes, io::Error>> + Send + 'static
where
    S: Stream<Item = Result<Bytes, E>> + Send + Unpin + 'static,
    E: Send + 'static,
{
    let state = Verify {
        inner,
        hasher: Sha256::new(),
        seen: 0,
        expected_size,
        expected_sha256: expected_sha256.to_owned(),
        held: None,
        fault,
        done: false,
    };
    futures_util::stream::unfold(state, |mut st| async move {
        loop {
            if st.done {
                return None;
            }
            match st.inner.next().await {
                Some(Ok(chunk)) => {
                    if chunk.is_empty() {
                        continue;
                    }
                    st.seen += chunk.len() as u64;
                    if st.seen > st.expected_size {
                        let item = st.fail(UploadFault::TooLong);
                        return item.map(|i| (i, st));
                    }
                    st.hasher.update(&chunk);
                    if let Some(prev) = st.held.replace(chunk) {
                        return Some((Ok(prev), st));
                    }
                }
                Some(Err(_)) => {
                    let item = st.fail(UploadFault::Read);
                    return item.map(|i| (i, st));
                }
                None => {
                    if st.seen < st.expected_size {
                        let item = st.fail(UploadFault::TooShort);
                        return item.map(|i| (i, st));
                    }
                    let digest = hex(&std::mem::take(&mut st.hasher).finalize());
                    if digest != st.expected_sha256 {
                        let item = st.fail(UploadFault::Mismatch);
                        return item.map(|i| (i, st));
                    }
                    st.done = true;
                    return st.held.take().map(|last| (Ok(last), st));
                }
            }
        }
    })
}

impl Storage {
    pub fn new(config: StorageConfig) -> Result<Storage, StorageError> {
        let url = reqwest::Url::parse(&config.endpoint)
            .map_err(|e| StorageError::Request(e.to_string()))?;
        let host = match (url.host_str(), url.port()) {
            (Some(h), Some(p)) => format!("{h}:{p}"),
            (Some(h), None) => h.to_owned(),
            (None, _) => return Err(StorageError::Request("the endpoint has no host".into())),
        };
        let http = reqwest::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(10))
            .build()
            .map_err(|e| StorageError::Request(e.to_string()))?;
        Ok(Storage { config, host, http })
    }

    pub fn bucket(&self) -> &str {
        &self.config.bucket
    }

    fn path(&self, key: &str) -> String {
        format!("/{}/{key}", self.config.bucket)
    }

    fn signed(&self, method: &str, key: &str, payload_sha256: &str) -> Vec<(String, String)> {
        let date = amz_date(OffsetDateTime::now_utc());
        let headers = [
            ("host", self.host.as_str()),
            ("x-amz-content-sha256", payload_sha256),
            ("x-amz-date", date.as_str()),
        ];
        let auth = authorization(
            &Credentials {
                access_key_id: &self.config.access_key_id,
                secret_access_key: self.config.secret_access_key.expose(),
                region: &self.config.region,
            },
            &SignInput {
                method,
                path: &self.path(key),
                headers: &headers,
                payload_sha256,
                amz_date: &date,
            },
        );
        vec![
            ("x-amz-content-sha256".into(), payload_sha256.to_owned()),
            ("x-amz-date".into(), date),
            ("authorization".into(), auth),
        ]
    }

    fn url(&self, key: &str) -> String {
        format!(
            "{}{}",
            self.config.endpoint,
            uri_encode_path(&self.path(key))
        )
    }

    pub async fn put<S>(
        &self,
        key: &str,
        sha256: &str,
        size: u64,
        media_type: &str,
        body: S,
    ) -> Result<(), StorageError>
    where
        S: Stream<Item = Result<Bytes, io::Error>> + Send + 'static,
    {
        let mut req = self
            .http
            .put(self.url(key))
            .header(reqwest::header::CONTENT_LENGTH, size)
            .header(reqwest::header::CONTENT_TYPE, media_type)
            .body(reqwest::Body::wrap_stream(body));
        for (k, v) in self.signed("PUT", key, sha256) {
            req = req.header(k, v);
        }
        let resp = req
            .send()
            .await
            .map_err(|e| StorageError::Request(e.to_string()))?;
        check(resp).await.map(|_| ())
    }

    pub async fn get(&self, key: &str) -> Result<Option<Object>, StorageError> {
        let mut req = self.http.get(self.url(key));
        for (k, v) in self.signed("GET", key, EMPTY_SHA256) {
            req = req.header(k, v);
        }
        let resp = req
            .send()
            .await
            .map_err(|e| StorageError::Request(e.to_string()))?;
        if resp.status() == reqwest::StatusCode::NOT_FOUND {
            return Ok(None);
        }
        let resp = check(resp).await?;
        let size = resp.content_length();
        let body = resp.bytes_stream().map_err(io::Error::other).boxed();
        Ok(Some(Object { size, body }))
    }
}

async fn check(resp: reqwest::Response) -> Result<reqwest::Response, StorageError> {
    if resp.status().is_success() {
        return Ok(resp);
    }
    let status = resp.status().as_u16();
    let body: String = resp
        .text()
        .await
        .unwrap_or_default()
        .chars()
        .take(500)
        .collect();
    Err(StorageError::Status { status, body })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn signs_the_aws_get_object_example() {
        let auth = authorization(
            &Credentials {
                access_key_id: "AKIAIOSFODNN7EXAMPLE",
                secret_access_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
                region: "us-east-1",
            },
            &SignInput {
                method: "GET",
                path: "/test.txt",
                headers: &[
                    ("Host", "examplebucket.s3.amazonaws.com"),
                    ("Range", "bytes=0-9"),
                    ("x-amz-content-sha256", EMPTY_SHA256),
                    ("x-amz-date", "20130524T000000Z"),
                ],
                payload_sha256: EMPTY_SHA256,
                amz_date: "20130524T000000Z",
            },
        );
        assert_eq!(
            auth,
            "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, \
             SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, \
             Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
        );
    }

    #[test]
    fn paths_are_encoded_segment_by_segment() {
        assert_eq!(uri_encode_path("/b/sha256/ab"), "/b/sha256/ab");
        assert_eq!(uri_encode_path("/b/a b+c"), "/b/a%20b%2Bc");
        assert_eq!(
            amz_date(time::macros::datetime!(2026-11-22 05:06:07 UTC)),
            "20261122T050607Z"
        );
    }

    async fn run(chunks: &[&'static [u8]], size: u64, sha: &str) -> (Vec<u8>, Option<UploadFault>) {
        let fault = Arc::new(Mutex::new(None));
        let inner = futures_util::stream::iter(
            chunks
                .iter()
                .map(|c| Ok::<_, io::Error>(Bytes::from_static(c)))
                .collect::<Vec<_>>(),
        );
        let items: Vec<Result<Bytes, io::Error>> =
            verifying(inner, size, sha, fault.clone()).collect().await;
        let mut out = Vec::new();
        for i in items {
            match i {
                Ok(b) => out.extend_from_slice(&b),
                Err(_) => break,
            }
        }
        let f = *fault.lock().unwrap();
        (out, f)
    }

    #[tokio::test]
    async fn the_last_chunk_waits_for_the_hash() {
        let sha = hex(&Sha256::digest(b"hello world"));
        assert_eq!(
            run(&[b"hello ", b"world"], 11, &sha).await,
            (b"hello world".to_vec(), None)
        );
        let (out, f) = run(&[b"hello ", b"there"], 11, &sha).await;
        assert_eq!(
            (out.as_slice(), f),
            (b"hello ".as_slice(), Some(UploadFault::Mismatch))
        );
        assert_eq!(
            run(&[b"hello ", b"world!"], 11, &sha).await.1,
            Some(UploadFault::TooLong)
        );
        assert_eq!(
            run(&[b"hello"], 11, &sha).await.1,
            Some(UploadFault::TooShort)
        );
        assert_eq!(run(&[], 0, EMPTY_SHA256).await, (Vec::new(), None));
    }
}
