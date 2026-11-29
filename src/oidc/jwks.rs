//! Our own JWKS cache (ADR-0008): TTL from `Cache-Control: max-age` clamped to [min, max]; an unknown `kid`
//! triggers one refetch, at most one per refetch interval process-wide.

use super::claims::OidcError;
use jsonwebtoken::jwk::Jwk;
use serde_json::Value;
use std::time::{Duration, Instant};
use tokio::sync::Mutex;

pub struct Jwks {
    uri: String,
    min_ttl: Duration,
    max_ttl: Duration,
    refetch_interval: Duration,
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    keys: Vec<Jwk>,
    expires: Option<Instant>,
    last_fetch: Option<Instant>,
}

/// `max-age` of a `Cache-Control` value, clamped; `no-store`, `no-cache` or none gives the minimum.
pub fn ttl_from(cache_control: Option<&str>, min: Duration, max: Duration) -> Duration {
    let mut ttl = None;
    for d in cache_control
        .unwrap_or("")
        .split(',')
        .map(|d| d.trim().to_ascii_lowercase())
    {
        if d == "no-store" || d == "no-cache" {
            return min;
        }
        if let Some(v) = d.strip_prefix("max-age=") {
            ttl = v
                .trim_matches('"')
                .parse::<u64>()
                .ok()
                .map(Duration::from_secs);
        }
    }
    ttl.unwrap_or(min).clamp(min, max)
}

impl Jwks {
    pub fn new(
        uri: String,
        min_ttl: Duration,
        max_ttl: Duration,
        refetch_interval: Duration,
    ) -> Jwks {
        Jwks {
            uri,
            min_ttl,
            max_ttl,
            refetch_interval,
            state: Mutex::default(),
        }
    }

    /// The key for `kid` (`None`: the only key, when the set has just one). Refetches when the cache is expired,
    /// or when the `kid` is unknown and the rate limit allows.
    pub async fn key(&self, http: &reqwest::Client, kid: Option<&str>) -> Result<Jwk, OidcError> {
        let mut st = self.state.lock().await;
        let now = Instant::now();
        let expired = st.expires.is_none_or(|t| t <= now);
        // an unknown kid refetches, but at most once per interval
        let unknown = find(&st.keys, kid).is_none()
            && st
                .last_fetch
                .is_none_or(|t| now.duration_since(t) >= self.refetch_interval);
        if (expired || unknown)
            && let Err(e) = self.fetch(http, &mut st).await
        {
            // keep serving the keys we have while the endpoint is down, and do not hammer it
            if st.keys.is_empty() {
                return Err(e);
            }
            st.expires = Some(Instant::now() + self.refetch_interval);
        }
        find(&st.keys, kid)
            .cloned()
            .ok_or_else(|| OidcError::Invalid("unknown signing key".into()))
    }

    async fn fetch(&self, http: &reqwest::Client, st: &mut State) -> Result<(), OidcError> {
        st.last_fetch = Some(Instant::now());
        let resp = http
            .get(&self.uri)
            .send()
            .await
            .and_then(reqwest::Response::error_for_status)
            .map_err(|e| OidcError::Unavailable(format!("JWKS: {e}")))?;
        let cc = resp
            .headers()
            .get(reqwest::header::CACHE_CONTROL)
            .and_then(|v| v.to_str().ok())
            .map(str::to_owned);
        let doc: Value = resp
            .json()
            .await
            .map_err(|e| OidcError::Unavailable(format!("JWKS: {e}")))?;
        // one unusable key does not spoil the set
        st.keys = doc
            .get("keys")
            .and_then(Value::as_array)
            .map(|a| {
                a.iter()
                    .filter(|k| k.get("use").and_then(Value::as_str) != Some("enc"))
                    .filter_map(|k| serde_json::from_value::<Jwk>(k.clone()).ok())
                    .collect()
            })
            .unwrap_or_default();
        st.expires = Some(Instant::now() + ttl_from(cc.as_deref(), self.min_ttl, self.max_ttl));
        Ok(())
    }
}

fn find<'a>(keys: &'a [Jwk], kid: Option<&str>) -> Option<&'a Jwk> {
    match kid {
        Some(k) => keys.iter().find(|j| j.common.key_id.as_deref() == Some(k)),
        None if keys.len() == 1 => keys.first(),
        None => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ttl_is_clamped() {
        let (min, max) = (Duration::from_secs(60), Duration::from_secs(86400));
        assert_eq!(
            ttl_from(Some("public, max-age=300"), min, max),
            Duration::from_secs(300)
        );
        assert_eq!(ttl_from(Some("max-age=5"), min, max), min);
        assert_eq!(ttl_from(Some("max-age=999999999"), min, max), max);
        assert_eq!(ttl_from(Some("no-store"), min, max), min);
        assert_eq!(ttl_from(Some("max-age=300, no-store"), min, max), min);
        assert_eq!(ttl_from(None, min, max), min);
    }
}
