//! The one generic OIDC provider adapter (ADR-0008). No code branches on issuer, provider name or claim vendor.

pub mod claims;
pub mod jwks;

use crate::{
    config::OidcConfig,
    http::health::{CheckStatus, ReadinessCheck},
};
use claims::{Expect, IdClaims, OidcError};
use futures_util::future::BoxFuture;
use jsonwebtoken::{Algorithm, DecodingKey, Validation, decode, decode_header};
use serde::Deserialize;
use serde_json::{Map, Value};
use std::{
    sync::{Arc, RwLock},
    time::Duration,
};

const ALLOWED_ALGS: [Algorithm; 6] = [
    Algorithm::RS256,
    Algorithm::RS384,
    Algorithm::RS512,
    Algorithm::ES256,
    Algorithm::ES384,
    Algorithm::PS256,
];

#[derive(Debug, Deserialize)]
struct Discovery {
    issuer: String,
    authorization_endpoint: String,
    token_endpoint: String,
    jwks_uri: String,
    end_session_endpoint: Option<String>,
    #[serde(default)]
    token_endpoint_auth_methods_supported: Vec<String>,
}

struct Loaded {
    disco: Discovery,
    jwks: jwks::Jwks,
}

/// What the token endpoint returned.
#[derive(Debug, Deserialize)]
pub struct TokenSet {
    pub id_token: Option<String>,
    pub refresh_token: Option<String>,
}

pub struct OidcProvider {
    cfg: OidcConfig,
    http: reqwest::Client,
    loaded: RwLock<Result<Arc<Loaded>, String>>,
}

impl OidcProvider {
    pub fn new(cfg: OidcConfig) -> Arc<OidcProvider> {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(10))
            .redirect(reqwest::redirect::Policy::none())
            .user_agent("matara")
            .build()
            .expect("the HTTP client builds");
        Arc::new(OidcProvider {
            cfg,
            http,
            loaded: RwLock::new(Err("discovery has not completed".into())),
        })
    }

    pub fn config(&self) -> &OidcConfig {
        &self.cfg
    }

    /// Discovery in the background, retried with backoff until it succeeds (`/readyz` is 503 until then).
    pub fn spawn_discovery(self: &Arc<Self>) {
        let me = self.clone();
        tokio::spawn(async move {
            let mut wait = Duration::from_secs(1);
            loop {
                match me.discover().await {
                    Ok(l) => {
                        *me.loaded.write().expect("lock") = Ok(Arc::new(l));
                        tracing::info!(issuer = %me.cfg.issuer, "OIDC discovery loaded");
                        return;
                    }
                    Err(e) => {
                        tracing::warn!(error = %e, "OIDC discovery failed, retrying");
                        *me.loaded.write().expect("lock") = Err(e.to_string());
                    }
                }
                tokio::time::sleep(wait).await;
                wait = (wait * 2).min(Duration::from_secs(30));
            }
        });
    }

    async fn discover(&self) -> Result<Loaded, OidcError> {
        let url = format!(
            "{}/.well-known/openid-configuration",
            self.cfg.issuer.trim_end_matches('/')
        );
        let unavailable = |e: reqwest::Error| OidcError::Unavailable(format!("discovery: {e}"));
        let d: Discovery = self
            .http
            .get(url)
            .send()
            .await
            .and_then(reqwest::Response::error_for_status)
            .map_err(unavailable)?
            .json()
            .await
            .map_err(unavailable)?;
        if d.issuer != self.cfg.issuer {
            return Err(OidcError::Invalid(
                "the discovery document's issuer differs from MATARA_OIDC_ISSUER".into(),
            ));
        }
        let jwks = jwks::Jwks::new(
            d.jwks_uri.clone(),
            self.cfg.jwks_min_ttl,
            self.cfg.jwks_max_ttl,
            self.cfg.jwks_refetch_interval,
        );
        Ok(Loaded { disco: d, jwks })
    }

    fn loaded(&self) -> Result<Arc<Loaded>, OidcError> {
        self.loaded
            .read()
            .expect("lock")
            .clone()
            .map_err(OidcError::Unavailable)
    }

    /// The origin of the authorization endpoint (for `form-action` of the CSP); `None` before discovery.
    pub fn provider_origins(&self) -> Vec<String> {
        let Ok(l) = self.loaded() else {
            return Vec::new();
        };
        [
            Some(l.disco.authorization_endpoint.as_str()),
            l.disco.end_session_endpoint.as_deref(),
        ]
        .into_iter()
        .flatten()
        .filter_map(origin_of)
        .fold(Vec::new(), |mut v, o| {
            if !v.contains(&o) {
                v.push(o);
            }
            v
        })
    }

    pub fn authorize_url(
        &self,
        state: &str,
        nonce: &str,
        challenge: &str,
    ) -> Result<String, OidcError> {
        let l = self.loaded()?;
        let q = serde_urlencoded::to_string([
            ("response_type", "code"),
            ("client_id", self.cfg.client_id.as_str()),
            ("redirect_uri", self.cfg.redirect_uri.as_str()),
            ("scope", &self.cfg.scopes.join(" ")),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256"),
        ])
        .map_err(|e| OidcError::Invalid(e.to_string()))?;
        let ep = &l.disco.authorization_endpoint;
        Ok(format!(
            "{ep}{}{q}",
            if ep.contains('?') { '&' } else { '?' }
        ))
    }

    pub fn end_session_url(&self, id_token_hint: &str, post_logout: &str) -> Option<String> {
        let l = self.loaded().ok()?;
        let ep = l.disco.end_session_endpoint.as_ref()?;
        let q = serde_urlencoded::to_string([
            ("id_token_hint", id_token_hint),
            ("post_logout_redirect_uri", post_logout),
            ("client_id", self.cfg.client_id.as_str()),
        ])
        .ok()?;
        Some(format!(
            "{ep}{}{q}",
            if ep.contains('?') { '&' } else { '?' }
        ))
    }

    async fn token_request(&self, form: &[(&str, &str)]) -> Result<TokenSet, OidcError> {
        let l = self.loaded()?;
        let post_auth = {
            let m = &l.disco.token_endpoint_auth_methods_supported;
            !m.is_empty()
                && !m.iter().any(|s| s == "client_secret_basic")
                && m.iter().any(|s| s == "client_secret_post")
        };
        let mut req = self.http.post(&l.disco.token_endpoint);
        let mut body: Vec<(&str, &str)> = form.to_vec();
        if post_auth {
            body.push(("client_id", &self.cfg.client_id));
            body.push(("client_secret", self.cfg.client_secret.expose()));
        } else {
            req = req.basic_auth(&self.cfg.client_id, Some(self.cfg.client_secret.expose()));
        }
        let resp = req
            .form(&body)
            .send()
            .await
            .map_err(|e| OidcError::Unavailable(format!("token endpoint: {e}")))?;
        let status = resp.status();
        if status.is_server_error() || matches!(status.as_u16(), 408 | 429) {
            return Err(OidcError::Unavailable(format!("token endpoint: {status}")));
        }
        if !status.is_success() {
            return Err(OidcError::Refused(format!("token endpoint: {status}")));
        }
        resp.json()
            .await
            .map_err(|e| OidcError::Refused(format!("token response: {e}")))
    }

    pub async fn exchange_code(&self, code: &str, verifier: &str) -> Result<TokenSet, OidcError> {
        self.token_request(&[
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", &self.cfg.redirect_uri),
            ("code_verifier", verifier),
        ])
        .await
    }

    pub async fn refresh(&self, refresh_token: &str) -> Result<TokenSet, OidcError> {
        self.token_request(&[
            ("grant_type", "refresh_token"),
            ("refresh_token", refresh_token),
        ])
        .await
    }

    /// Signature (allow-listed `alg`, key from our JWKS cache) and the claim checks of ADR-0008.
    pub async fn validate_id_token(
        &self,
        token: &str,
        nonce: Option<&str>,
    ) -> Result<IdClaims, OidcError> {
        let l = self.loaded()?;
        let header = allowed_header(token)?;
        let jwk = l.jwks.key(&self.http, header.kid.as_deref()).await?;
        let data = verify_signature(token, &header, &jwk)?;
        claims::check(
            data.claims,
            &Expect {
                issuer: &self.cfg.issuer,
                client_id: &self.cfg.client_id,
                nonce,
                now: time::OffsetDateTime::now_utc().unix_timestamp(),
                skew: i64::try_from(self.cfg.clock_skew.as_secs()).unwrap_or(60),
            },
        )
    }
}

/// The token's header, when its `alg` is on the allow-list (never `none`, never `HS*`).
fn allowed_header(token: &str) -> Result<jsonwebtoken::Header, OidcError> {
    let header = decode_header(token).map_err(|e| OidcError::Invalid(e.to_string()))?;
    if !ALLOWED_ALGS.contains(&header.alg) {
        return Err(OidcError::Invalid("algorithm not allowed".into()));
    }
    Ok(header)
}

/// The signature against the key: the key's own `alg`, when it names one, must be the token's, and the key family
/// must fit the algorithm. `exp`, `aud` and the rest are checked by `claims::check`.
fn verify_signature(
    token: &str,
    header: &jsonwebtoken::Header,
    jwk: &jsonwebtoken::jwk::Jwk,
) -> Result<jsonwebtoken::TokenData<Map<String, Value>>, OidcError> {
    if jwk
        .common
        .key_algorithm
        .is_some_and(|k| serde_json::to_value(k).ok() != serde_json::to_value(header.alg).ok())
    {
        return Err(OidcError::Invalid(
            "key algorithm differs from the token's".into(),
        ));
    }
    let key = DecodingKey::from_jwk(jwk).map_err(|e| OidcError::Invalid(e.to_string()))?;
    let mut v = Validation::new(header.alg);
    v.required_spec_claims.clear();
    v.validate_exp = false;
    v.validate_aud = false;
    decode(token, &key, &v).map_err(|e| OidcError::Invalid(e.to_string()))
}

fn origin_of(url: &str) -> Option<String> {
    let (scheme, rest) = url.split_once("://")?;
    let host = rest.split(['/', '?', '#']).next()?;
    (!host.is_empty()).then(|| format!("{scheme}://{host}"))
}

/// `/readyz`: `ok` once discovery is loaded.
pub struct OidcCheck(pub Arc<OidcProvider>);

impl ReadinessCheck for OidcCheck {
    fn name(&self) -> &'static str {
        "oidc"
    }
    fn check(&self) -> BoxFuture<'_, CheckStatus> {
        Box::pin(async move {
            match self.0.loaded() {
                Ok(_) => CheckStatus::Ok,
                Err(e) => CheckStatus::Failed(e.to_string()),
            }
        })
    }
}

#[cfg(test)]
mod test_keys;

#[cfg(test)]
mod alg_tests {
    use super::{test_keys::*, *};
    use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD as B64};
    use jsonwebtoken::{EncodingKey, Header, encode, jwk::Jwk};
    use serde_json::json;

    fn rsa_jwk(alg: Option<&str>) -> Jwk {
        let mut j = json!({"kty": "RSA", "kid": "k1", "n": RSA_N, "e": RSA_E});
        if let Some(a) = alg {
            j["alg"] = json!(a);
        }
        serde_json::from_value(j).unwrap()
    }

    fn token(alg: Algorithm, key: &EncodingKey) -> String {
        let mut h = Header::new(alg);
        h.kid = Some("k1".into());
        encode(&h, &json!({"sub": "s"}), key).unwrap()
    }

    fn verify(token: &str, jwk: &Jwk) -> Result<(), OidcError> {
        let header = allowed_header(token)?;
        verify_signature(token, &header, jwk).map(|_| ())
    }

    #[test]
    fn a_good_rs256_token_verifies() {
        let t = token(
            Algorithm::RS256,
            &EncodingKey::from_rsa_pem(RSA_PRIVATE_PEM.as_bytes()).unwrap(),
        );
        assert!(verify(&t, &rsa_jwk(None)).is_ok());
        assert!(verify(&t, &rsa_jwk(Some("RS256"))).is_ok());
    }

    #[test]
    fn alg_none_is_refused() {
        let t = format!(
            "{}.{}.",
            B64.encode(br#"{"alg":"none","kid":"k1"}"#),
            B64.encode(br#"{"sub":"s"}"#)
        );
        assert!(matches!(
            verify(&t, &rsa_jwk(None)),
            Err(OidcError::Invalid(_))
        ));
    }

    #[test]
    fn hs256_signed_with_the_public_key_is_refused() {
        // the classic key confusion: the RSA public key used as an HMAC secret
        let t = token(
            Algorithm::HS256,
            &EncodingKey::from_secret(RSA_PUBLIC_PEM.as_bytes()).unwrap(),
        );
        let Err(OidcError::Invalid(why)) = verify(&t, &rsa_jwk(None)) else {
            panic!("HS256 must be refused");
        };
        assert!(why.contains("not allowed"), "{why}");
    }

    #[test]
    fn a_token_alg_that_differs_from_the_keys_alg_is_refused() {
        let t = token(
            Algorithm::RS256,
            &EncodingKey::from_rsa_pem(RSA_PRIVATE_PEM.as_bytes()).unwrap(),
        );
        let Err(OidcError::Invalid(why)) = verify(&t, &rsa_jwk(Some("RS384"))) else {
            panic!("alg mismatch must be refused");
        };
        assert!(why.contains("differs"), "{why}");
    }

    #[test]
    fn an_es256_token_against_an_rsa_key_is_refused() {
        let t = token(
            Algorithm::ES256,
            &EncodingKey::from_ec_pem(EC_PRIVATE_PEM.as_bytes()).unwrap(),
        );
        assert!(matches!(
            verify(&t, &rsa_jwk(None)),
            Err(OidcError::Invalid(_))
        ));
    }

    #[test]
    fn a_tampered_signature_is_refused() {
        let t = token(
            Algorithm::RS256,
            &EncodingKey::from_rsa_pem(RSA_PRIVATE_PEM.as_bytes()).unwrap(),
        );
        let (head, _) = t.rsplit_once('.').unwrap();
        let forged = format!("{head}.{}", B64.encode([0u8; 256]));
        assert!(matches!(
            verify(&forged, &rsa_jwk(None)),
            Err(OidcError::Invalid(_))
        ));
    }
}
