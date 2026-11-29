use axum::{
    Router,
    body::{Body, Bytes},
    extract::{Path, State},
    http::{HeaderMap, Method, StatusCode},
    response::{IntoResponse, Response},
    routing::any,
};
use matara::{
    config::{Secret, StorageConfig},
    domain::file::hex,
    storage::{Credentials, SignInput, authorization},
};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

pub const ACCESS_KEY: &str = "GKtestaccesskey";
pub const SECRET_KEY: &str = "test-secret-access-key";
pub const REGION: &str = "garage";
pub const BUCKET: &str = "matara-test";

type Objects = HashMap<String, (String, Vec<u8>)>;

#[derive(Clone, Default)]
pub struct FakeS3 {
    pub objects: Arc<Mutex<Objects>>,
    pub refused: Arc<Mutex<Vec<String>>>,
}

pub struct Running {
    pub fake: FakeS3,
    pub config: StorageConfig,
}

impl FakeS3 {
    pub fn object(&self, key: &str) -> Option<(String, Vec<u8>)> {
        self.objects.lock().unwrap().get(key).cloned()
    }

    pub fn count(&self) -> usize {
        self.objects.lock().unwrap().len()
    }

    fn refuse(&self, why: String) -> Response {
        self.refused.lock().unwrap().push(why.clone());
        (StatusCode::FORBIDDEN, why).into_response()
    }
}

fn header<'a>(h: &'a HeaderMap, name: &str) -> &'a str {
    h.get(name).and_then(|v| v.to_str().ok()).unwrap_or("")
}

async fn handle(
    State(fake): State<FakeS3>,
    method: Method,
    Path((bucket, key)): Path<(String, String)>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if bucket != BUCKET {
        return fake.refuse(format!("no bucket {bucket}"));
    }
    let payload = header(&headers, "x-amz-content-sha256");
    let date = header(&headers, "x-amz-date");
    if date.len() != 16 {
        return fake.refuse("no x-amz-date".into());
    }
    let expected = authorization(
        &Credentials {
            access_key_id: ACCESS_KEY,
            secret_access_key: SECRET_KEY,
            region: REGION,
        },
        &SignInput {
            method: method.as_str(),
            path: &format!("/{bucket}/{key}"),
            headers: &[
                ("host", header(&headers, "host")),
                ("x-amz-content-sha256", payload),
                ("x-amz-date", date),
            ],
            payload_sha256: payload,
            amz_date: date,
        },
    );
    if header(&headers, "authorization") != expected {
        return fake.refuse("bad signature".into());
    }
    match method {
        Method::PUT => {
            if hex(&Sha256::digest(&body)) != payload {
                return fake.refuse("x-amz-content-sha256 does not match the body".into());
            }
            let ct = header(&headers, "content-type").to_owned();
            fake.objects
                .lock()
                .unwrap()
                .insert(key, (ct, body.to_vec()));
            StatusCode::OK.into_response()
        }
        Method::GET => match fake.object(&key) {
            Some((ct, bytes)) => ([("content-type", ct)], Body::from(bytes)).into_response(),
            None => StatusCode::NOT_FOUND.into_response(),
        },
        _ => StatusCode::METHOD_NOT_ALLOWED.into_response(),
    }
}

pub async fn start() -> Running {
    let fake = FakeS3::default();
    let app = Router::new()
        .route("/{bucket}/{*key}", any(handle))
        .with_state(fake.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await });
    Running {
        fake,
        config: StorageConfig {
            endpoint: format!("http://{addr}"),
            region: REGION.into(),
            bucket: BUCKET.into(),
            access_key_id: ACCESS_KEY.into(),
            secret_access_key: Secret::new(SECRET_KEY),
        },
    }
}
