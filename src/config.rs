//! Configuration (SPEC §8): environment only, read once at boot into a typed, validated struct.
//! Every invalid value is reported with the variable's name, never with a secret's value.

use crate::domain::principal::Role;
use base64::Engine;
use std::{fmt, net::SocketAddr, time::Duration};

/// A value that never prints.
#[derive(Clone, PartialEq, Eq)]
pub struct Secret(String);

impl Secret {
    pub fn new(s: impl Into<String>) -> Self {
        Secret(s.into())
    }
    pub fn expose(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for Secret {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Secret([redacted])")
    }
}

/// Key material that never prints.
#[derive(Clone, PartialEq, Eq)]
pub struct SecretBytes(Vec<u8>);

impl SecretBytes {
    pub fn expose(&self) -> &[u8] {
        &self.0
    }
}

impl fmt::Debug for SecretBytes {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("SecretBytes([redacted])")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LogFormat {
    Json,
    Pretty,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OidcConfig {
    pub issuer: String,
    pub client_id: String,
    pub client_secret: Secret,
    pub redirect_uri: String,
    pub scopes: Vec<String>,
    pub display_name: String,
    pub role_claim: Option<String>,
    pub role_map: Vec<(String, Role)>,
    pub jwks_min_ttl: Duration,
    pub jwks_max_ttl: Duration,
    pub jwks_refetch_interval: Duration,
    pub clock_skew: Duration,
}

/// Where Files are kept: an S3-compatible bucket reached with path-style requests signed with SigV4.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StorageConfig {
    pub endpoint: String,
    pub region: String,
    pub bucket: String,
    pub access_key_id: String,
    pub secret_access_key: Secret,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    /// Origin without a trailing slash, e.g. `https://matara.example.com`.
    pub base_url: String,
    pub listen: SocketAddr,
    pub database_url: Secret,
    pub db_max_connections: u32,
    /// Decoded `MATARA_SECRET_KEY` (at least 32 bytes); HKDF input for every sub-key (ADR-0009).
    pub secret_key: SecretBytes,
    pub password_enabled: bool,
    pub oidc: Option<OidcConfig>,
    pub default_role: Role,
    pub bootstrap_admin_oidc: Option<(String, String)>,
    pub bootstrap_admin_password: Option<(String, Secret)>,
    pub session_access_ttl: Duration,
    pub session_absolute_ttl: Duration,
    pub password_min_length: usize,
    pub signin_max_attempts: u32,
    pub idempotency_ttl: Duration,
    pub max_body_bytes: usize,
    pub request_timeout: Duration,
    pub sse_heartbeat_interval: Duration,
    /// How long a runner may be silent before Matara finds it not responding (ADR-0026); the rule's other times
    /// follow from it (`domain::responding::Times`).
    pub runner_silent_after: Duration,
    pub stream_poll_interval: Duration,
    pub ws_auth_recheck_interval: Duration,
    pub ws_max_message_bytes: usize,
    pub ws_max_subscriptions: usize,
    pub ws_outbound_queue: usize,
    /// Off when no storage variable is set: the File endpoints then answer `503`.
    pub storage: Option<StorageConfig>,
    pub file_max_bytes: u64,
    pub log: String,
    pub log_format: LogFormat,
}

/// Every problem found, one line each, each naming its variable.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("invalid configuration:\n{}", .0.join("\n"))]
pub struct ConfigError(pub Vec<String>);

const HOUR: Duration = Duration::from_secs(3600);
/// Longest password accepted anywhere (SPEC §5.2).
pub const PASSWORD_MAX_LENGTH: usize = 1024;

/// The bootstrap email: at most 320 characters (SPEC §1.2), one `@` with text on both sides, no whitespace.
fn check_bootstrap_email(email: &str) -> Result<(), &'static str> {
    let ok_shape = email
        .split_once('@')
        .is_some_and(|(l, d)| !l.is_empty() && !d.is_empty() && !d.contains('@'))
        && !email.chars().any(char::is_whitespace);
    if email.chars().count() > 320 {
        Err("must be at most 320 characters")
    } else if !ok_shape {
        Err("must look like an email address (local@domain)")
    } else {
        Ok(())
    }
}

const MIB2: usize = 2 * 1024 * 1024;

struct Reader<'a> {
    get: &'a dyn Fn(&str) -> Option<String>,
    errors: Vec<String>,
}

impl Reader<'_> {
    /// Unset and empty both mean "not set".
    fn opt(&self, name: &str) -> Option<String> {
        (self.get)(name).filter(|v| !v.is_empty())
    }

    fn fail(&mut self, name: &str, why: impl fmt::Display) {
        self.errors.push(format!("{name}: {why}"));
    }

    fn required(&mut self, name: &str) -> Option<String> {
        let v = self.opt(name);
        if v.is_none() {
            self.fail(name, "is required");
        }
        v
    }

    fn parsed<T>(
        &mut self,
        name: &str,
        default: T,
        parse: impl FnOnce(&str) -> Result<T, String>,
    ) -> T {
        match self.opt(name) {
            None => default,
            Some(v) => match parse(&v) {
                Ok(t) => t,
                Err(why) => {
                    self.fail(name, why);
                    default
                }
            },
        }
    }

    fn duration(
        &mut self,
        name: &str,
        default: Duration,
        min: Duration,
        max: Option<Duration>,
    ) -> Duration {
        let d = self.parsed(name, default, |v| {
            humantime::parse_duration(v)
                .map_err(|e| format!("not a duration like 30s or 15m ({e})"))
        });
        if d < min {
            self.fail(
                name,
                format!("must be at least {}", humantime::format_duration(min)),
            );
        }
        if let Some(max) = max.filter(|m| d > *m) {
            self.fail(
                name,
                format!("must be at most {}", humantime::format_duration(max)),
            );
        }
        d
    }

    fn int<T: std::str::FromStr + PartialOrd + fmt::Display + Copy>(
        &mut self,
        name: &str,
        default: T,
        min: T,
        max: Option<T>,
    ) -> T {
        let n = self.parsed(name, default, |v| {
            v.parse::<T>().map_err(|_| "not a whole number".to_owned())
        });
        if n < min {
            self.fail(name, format!("must be at least {min}"));
        }
        if let Some(max) = max.filter(|m| n > *m) {
            self.fail(name, format!("must be at most {max}"));
        }
        n
    }

    fn boolean(&mut self, name: &str, default: bool) -> bool {
        self.parsed(name, default, |v| match v {
            "true" => Ok(true),
            "false" => Ok(false),
            _ => Err("must be `true` or `false`".to_owned()),
        })
    }

    fn role(&mut self, name: &str, default: Role) -> Role {
        self.parsed(name, default, |v| match parse_assignable_role(v) {
            Some(r) => Ok(r),
            None => Err("must be admin, member or viewer".to_owned()),
        })
    }
}

fn parse_assignable_role(v: &str) -> Option<Role> {
    match v {
        "admin" => Some(Role::Admin),
        "member" => Some(Role::Member),
        "viewer" => Some(Role::Viewer),
        _ => None,
    }
}

/// `MATARA_BASE_URL`: `http(s)://host[:port]` with no path other than `/`, no query, no fragment, no userinfo.
pub fn parse_base_url(v: &str) -> Result<String, String> {
    let rest = v
        .strip_prefix("https://")
        .or_else(|| v.strip_prefix("http://"))
        .ok_or("must be an absolute http or https URL")?;
    let host = rest.strip_suffix('/').unwrap_or(rest);
    if host.is_empty()
        || host.contains(['/', '?', '#', '@'])
        || host.chars().any(char::is_whitespace)
    {
        return Err("must be an origin without path, query, fragment or credentials".to_owned());
    }
    let scheme_len = v.len() - rest.len();
    Ok(format!("{}{}", &v[..scheme_len], host))
}

fn origin_of(url: &str) -> Option<&str> {
    let scheme_end = url.find("://")? + 3;
    let end = url[scheme_end..]
        .find(['/', '?', '#'])
        .map_or(url.len(), |i| scheme_end + i);
    Some(&url[..end])
}

fn decode_secret_key(v: &str) -> Result<Vec<u8>, String> {
    let v = v.trim_end_matches('=');
    let engines = [
        base64::engine::general_purpose::STANDARD_NO_PAD,
        base64::engine::general_purpose::URL_SAFE_NO_PAD,
    ];
    let bytes = engines
        .iter()
        .find_map(|e| e.decode(v).ok())
        .ok_or("must be base64 (standard or url-safe)")?;
    if bytes.len() < 32 {
        return Err("must decode to at least 32 bytes".to_owned());
    }
    Ok(bytes)
}

fn parse_role_map(v: &str) -> Result<Vec<(String, Role)>, String> {
    let mut out = Vec::new();
    for pair in v.split(',').map(str::trim).filter(|p| !p.is_empty()) {
        let (value, role) = pair
            .split_once('=')
            .ok_or("entries must be `value=role`, comma-separated")?;
        let (value, role) = (value.trim(), role.trim());
        if value.is_empty() {
            return Err("entries must be `value=role` with a non-empty value".to_owned());
        }
        if role == "owner" {
            return Err("the owner role cannot be mapped".to_owned());
        }
        let role = parse_assignable_role(role).ok_or("roles must be admin, member or viewer")?;
        out.push((value.to_owned(), role));
    }
    Ok(out)
}

pub const FILE_MAX_BYTES_DEFAULT: u64 = 100 * 1024 * 1024;
const FILE_MAX_BYTES_CEILING: u64 = 5 * 1024 * 1024 * 1024;

const STORAGE_VARS: [&str; 4] = [
    "MATARA_STORAGE_ENDPOINT",
    "MATARA_STORAGE_BUCKET",
    "MATARA_STORAGE_ACCESS_KEY_ID",
    "MATARA_STORAGE_SECRET_ACCESS_KEY",
];

fn read_storage(r: &mut Reader<'_>) -> Option<StorageConfig> {
    let set: Vec<&str> = STORAGE_VARS
        .into_iter()
        .filter(|n| r.opt(n).is_some())
        .collect();
    if set.is_empty() {
        if r.opt("MATARA_STORAGE_REGION").is_some() {
            r.fail(
                "MATARA_STORAGE_REGION",
                "needs MATARA_STORAGE_ENDPOINT, MATARA_STORAGE_BUCKET, MATARA_STORAGE_ACCESS_KEY_ID and MATARA_STORAGE_SECRET_ACCESS_KEY",
            );
        }
        return None;
    }
    if set.len() < STORAGE_VARS.len() {
        for n in STORAGE_VARS.into_iter().filter(|n| !set.contains(n)) {
            r.fail(n, "is required when any MATARA_STORAGE_ variable is set");
        }
        return None;
    }
    let endpoint = r.opt("MATARA_STORAGE_ENDPOINT").unwrap_or_default();
    let endpoint = match parse_base_url(&endpoint) {
        Ok(e) => e,
        Err(why) => {
            r.fail("MATARA_STORAGE_ENDPOINT", why);
            String::new()
        }
    };
    let bucket = r.opt("MATARA_STORAGE_BUCKET").unwrap_or_default();
    let bucket_ok = (3..=63).contains(&bucket.len())
        && bucket
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'.')
        && bucket.starts_with(|c: char| c.is_ascii_alphanumeric())
        && bucket.ends_with(|c: char| c.is_ascii_alphanumeric());
    if !bucket_ok {
        r.fail(
            "MATARA_STORAGE_BUCKET",
            "must be a bucket name: 3 to 63 of a-z, 0-9, '-' and '.', starting and ending with a letter or digit",
        );
    }
    let region = r
        .opt("MATARA_STORAGE_REGION")
        .unwrap_or_else(|| "us-east-1".to_owned());
    if !region
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        r.fail(
            "MATARA_STORAGE_REGION",
            "must be letters, digits, '-' and '_'",
        );
    }
    let access_key_id = r.opt("MATARA_STORAGE_ACCESS_KEY_ID").unwrap_or_default();
    if !access_key_id.bytes().all(|b| (0x21..=0x7e).contains(&b)) {
        r.fail(
            "MATARA_STORAGE_ACCESS_KEY_ID",
            "must be printable ASCII without spaces",
        );
    }
    let secret_access_key = Secret::new(
        r.opt("MATARA_STORAGE_SECRET_ACCESS_KEY")
            .unwrap_or_default(),
    );
    Some(StorageConfig {
        endpoint,
        region,
        bucket,
        access_key_id,
        secret_access_key,
    })
}

impl Config {
    /// The times of the rule of whether runners respond, from `runner_silent_after`.
    pub fn responding(&self) -> crate::domain::responding::Times {
        crate::domain::responding::Times {
            silent_after: time::Duration::try_from(self.runner_silent_after)
                .unwrap_or(time::Duration::seconds(60)),
        }
    }

    pub fn from_env() -> Result<Config, ConfigError> {
        Self::from_lookup(|name| std::env::var(name).ok())
    }

    /// Read every variable through `get` (tests pass a map; `from_env` passes the process environment).
    pub fn from_lookup(get: impl Fn(&str) -> Option<String>) -> Result<Config, ConfigError> {
        let mut r = Reader {
            get: &get,
            errors: Vec::new(),
        };

        let base_url = r
            .required("MATARA_BASE_URL")
            .and_then(|v| match parse_base_url(&v) {
                Ok(o) => Some(o),
                Err(why) => {
                    r.fail("MATARA_BASE_URL", why);
                    None
                }
            })
            .unwrap_or_default();
        let listen = r.parsed(
            "MATARA_LISTEN",
            SocketAddr::from(([127, 0, 0, 1], 8080)),
            |v| {
                v.parse()
                    .map_err(|_| "must be a socket address like 127.0.0.1:8080".to_owned())
            },
        );
        let database_url = r
            .required("DATABASE_URL")
            .map(Secret::new)
            .unwrap_or(Secret::new(""));
        let db_max_connections = r.int("MATARA_DB_MAX_CONNECTIONS", 20u32, 2, None);
        let secret_key = match r.required("MATARA_SECRET_KEY") {
            None => SecretBytes(Vec::new()),
            Some(v) => decode_secret_key(&v).map_or_else(
                |why| {
                    r.fail("MATARA_SECRET_KEY", why);
                    SecretBytes(Vec::new())
                },
                SecretBytes,
            ),
        };
        let password_enabled = r.boolean("MATARA_AUTH_PASSWORD_ENABLED", true);
        if !password_enabled && r.opt("MATARA_OIDC_ISSUER").is_none() {
            r.fail(
                "MATARA_AUTH_PASSWORD_ENABLED",
                "is false and MATARA_OIDC_ISSUER is not set: nobody could sign in; enable at least one strategy",
            );
        }
        let default_role = r.role("MATARA_DEFAULT_ROLE", Role::Viewer);

        // OIDC
        let jwks_min_ttl = r.duration(
            "MATARA_OIDC_JWKS_MIN_TTL",
            Duration::from_secs(60),
            Duration::from_secs(1),
            None,
        );
        let jwks_max_ttl = r.duration(
            "MATARA_OIDC_JWKS_MAX_TTL",
            24 * HOUR,
            Duration::from_secs(1),
            None,
        );
        if jwks_min_ttl > jwks_max_ttl {
            r.fail(
                "MATARA_OIDC_JWKS_MIN_TTL",
                "must not exceed MATARA_OIDC_JWKS_MAX_TTL",
            );
        }
        let jwks_refetch_interval = r.duration(
            "MATARA_OIDC_JWKS_REFETCH_INTERVAL",
            Duration::from_secs(10),
            Duration::ZERO,
            None,
        );
        let clock_skew = r.duration(
            "MATARA_OIDC_CLOCK_SKEW",
            Duration::from_secs(60),
            Duration::ZERO,
            None,
        );
        let role_claim = r.opt("MATARA_OIDC_ROLE_CLAIM");
        let role_map = r.parsed("MATARA_OIDC_ROLE_MAP", Vec::new(), parse_role_map);
        if !role_map.is_empty() && role_claim.is_none() {
            r.fail("MATARA_OIDC_ROLE_MAP", "requires MATARA_OIDC_ROLE_CLAIM");
        }
        let issuer = r.opt("MATARA_OIDC_ISSUER");
        let oidc = issuer.map(|issuer| {
            if issuer.chars().count() > 2048 {
                r.fail("MATARA_OIDC_ISSUER", "must be at most 2048 characters");
            }
            let client_id = r.required("MATARA_OIDC_CLIENT_ID").unwrap_or_default();
            let client_secret = r.required("MATARA_OIDC_CLIENT_SECRET").unwrap_or_default();
            let redirect_uri = match r.opt("MATARA_OIDC_REDIRECT_URI") {
                None => format!("{base_url}/auth/oidc/callback"),
                Some(v) => {
                    if origin_of(&v) != Some(base_url.as_str()) || base_url.is_empty() {
                        r.fail(
                            "MATARA_OIDC_REDIRECT_URI",
                            "must be on the origin of MATARA_BASE_URL",
                        );
                    }
                    v
                }
            };
            let mut scopes: Vec<String> = r
                .opt("MATARA_OIDC_SCOPES")
                .unwrap_or_else(|| "openid email profile".to_owned())
                .split_whitespace()
                .map(str::to_owned)
                .collect();
            if !scopes.iter().any(|s| s == "openid") {
                scopes.insert(0, "openid".to_owned());
            }
            OidcConfig {
                issuer,
                client_id,
                client_secret: Secret::new(client_secret),
                redirect_uri,
                scopes,
                display_name: r
                    .opt("MATARA_OIDC_DISPLAY_NAME")
                    .unwrap_or_else(|| "single sign-on".to_owned()),
                role_claim: role_claim.clone(),
                role_map: role_map.clone(),
                jwks_min_ttl,
                jwks_max_ttl,
                jwks_refetch_interval,
                clock_skew,
            }
        });

        // Bootstrap
        let b_iss = r.opt("MATARA_BOOTSTRAP_ADMIN_ISSUER");
        let b_sub = r.opt("MATARA_BOOTSTRAP_ADMIN_SUB");
        let bootstrap_admin_oidc = match (b_iss, b_sub) {
            (Some(i), Some(s)) => Some((i, s)),
            (None, None) => None,
            _ => {
                r.fail(
                    "MATARA_BOOTSTRAP_ADMIN_ISSUER",
                    "MATARA_BOOTSTRAP_ADMIN_ISSUER and MATARA_BOOTSTRAP_ADMIN_SUB must be set together",
                );
                None
            }
        };
        let b_email = r.opt("MATARA_BOOTSTRAP_ADMIN_EMAIL");
        let b_pw = r.opt("MATARA_BOOTSTRAP_ADMIN_PASSWORD");
        let bootstrap_admin_password = match (b_email, b_pw) {
            (Some(e), Some(p)) => {
                if !password_enabled {
                    r.fail(
                        "MATARA_BOOTSTRAP_ADMIN_EMAIL",
                        "needs MATARA_AUTH_PASSWORD_ENABLED=true",
                    );
                }
                Some((e, Secret::new(p)))
            }
            (None, None) => None,
            _ => {
                r.fail(
                    "MATARA_BOOTSTRAP_ADMIN_EMAIL",
                    "MATARA_BOOTSTRAP_ADMIN_EMAIL and MATARA_BOOTSTRAP_ADMIN_PASSWORD must be set together",
                );
                None
            }
        };

        let session_access_ttl = r.duration(
            "MATARA_SESSION_ACCESS_TTL",
            Duration::from_secs(15 * 60),
            Duration::from_secs(1),
            None,
        );
        let session_absolute_ttl = r.duration(
            "MATARA_SESSION_ABSOLUTE_TTL",
            12 * HOUR,
            Duration::from_secs(1),
            None,
        );
        if session_absolute_ttl < session_access_ttl {
            r.fail(
                "MATARA_SESSION_ABSOLUTE_TTL",
                "must be at least MATARA_SESSION_ACCESS_TTL",
            );
        }
        let password_min_length = r.int(
            "MATARA_PASSWORD_MIN_LENGTH",
            12usize,
            8,
            Some(PASSWORD_MAX_LENGTH),
        );
        if let Some((email, password)) = &bootstrap_admin_password {
            if let Err(why) = check_bootstrap_email(email) {
                r.fail("MATARA_BOOTSTRAP_ADMIN_EMAIL", why);
            }
            let len = password.expose().chars().count();
            if !(password_min_length..=PASSWORD_MAX_LENGTH).contains(&len) {
                r.fail(
                    "MATARA_BOOTSTRAP_ADMIN_PASSWORD",
                    format!(
                        "must be {password_min_length} to {PASSWORD_MAX_LENGTH} characters (MATARA_PASSWORD_MIN_LENGTH)"
                    ),
                );
            }
        }
        let signin_max_attempts = r.int("MATARA_SIGNIN_MAX_ATTEMPTS", 10u32, 1, None);
        let idempotency_ttl = r.duration("MATARA_IDEMPOTENCY_TTL", 24 * HOUR, 24 * HOUR, None);
        let max_body_bytes = r.int("MATARA_MAX_BODY_BYTES", MIB2, MIB2, None);
        let request_timeout = r.duration(
            "MATARA_REQUEST_TIMEOUT",
            Duration::from_secs(30),
            Duration::from_millis(1),
            None,
        );
        let sse_heartbeat_interval = r.duration(
            "MATARA_SSE_HEARTBEAT_INTERVAL",
            Duration::from_secs(15),
            Duration::from_millis(1),
            Some(Duration::from_secs(30)),
        );
        let runner_silent_after = r.duration(
            "MATARA_RUNNER_SILENT_AFTER",
            Duration::from_secs(60),
            Duration::from_secs(1),
            None,
        );
        let stream_poll_interval = r.duration(
            "MATARA_STREAM_POLL_INTERVAL",
            Duration::from_secs(5),
            Duration::from_millis(1),
            None,
        );
        let ws_auth_recheck_interval = r.duration(
            "MATARA_WS_AUTH_RECHECK_INTERVAL",
            Duration::from_secs(30),
            Duration::from_millis(1),
            None,
        );
        let ws_max_message_bytes = r.int("MATARA_WS_MAX_MESSAGE_BYTES", MIB2, 1, None);
        let ws_max_subscriptions = r.int("MATARA_WS_MAX_SUBSCRIPTIONS", 100usize, 1, None);
        let ws_outbound_queue = r.int("MATARA_WS_OUTBOUND_QUEUE", 1024usize, 1, None);

        let storage = read_storage(&mut r);
        let file_max_bytes = r.int(
            "MATARA_FILE_MAX_BYTES",
            FILE_MAX_BYTES_DEFAULT,
            1,
            Some(FILE_MAX_BYTES_CEILING),
        );

        let log = r.opt("MATARA_LOG").unwrap_or_else(|| "info".to_owned());
        if tracing_subscriber::EnvFilter::try_new(&log).is_err() {
            r.fail("MATARA_LOG", "not a valid tracing filter");
        }
        let log_format = r.parsed("MATARA_LOG_FORMAT", LogFormat::Json, |v| match v {
            "json" => Ok(LogFormat::Json),
            "pretty" => Ok(LogFormat::Pretty),
            _ => Err("must be `json` or `pretty`".to_owned()),
        });

        if !r.errors.is_empty() {
            return Err(ConfigError(r.errors));
        }
        Ok(Config {
            base_url,
            listen,
            database_url,
            db_max_connections,
            secret_key,
            password_enabled,
            oidc,
            default_role,
            bootstrap_admin_oidc,
            bootstrap_admin_password,
            session_access_ttl,
            session_absolute_ttl,
            password_min_length,
            signin_max_attempts,
            idempotency_ttl,
            max_body_bytes,
            request_timeout,
            sse_heartbeat_interval,
            runner_silent_after,
            stream_poll_interval,
            ws_auth_recheck_interval,
            ws_max_message_bytes,
            ws_max_subscriptions,
            ws_outbound_queue,
            storage,
            file_max_bytes,
            log,
            log_format,
        })
    }

    /// A configuration for tests: required variables set to harmless values.
    pub fn for_tests(database_url: &str) -> Config {
        let url = database_url.to_owned();
        Config::from_lookup(move |n| match n {
            "MATARA_BASE_URL" => Some("http://localhost:8080".to_owned()),
            "DATABASE_URL" => Some(url.clone()),
            "MATARA_SECRET_KEY" => Some("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8".to_owned()),
            _ => None,
        })
        .expect("test configuration is valid")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    const KEY: &str = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"; // 32 bytes

    fn load(extra: &[(&str, &str)]) -> Result<Config, ConfigError> {
        let mut m: HashMap<String, String> = [
            ("MATARA_BASE_URL", "https://matara.example.com"),
            ("DATABASE_URL", "postgres://u:pw@localhost/db"),
            ("MATARA_SECRET_KEY", KEY),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_owned(), v.to_owned()))
        .collect();
        for (k, v) in extra {
            m.insert((*k).to_owned(), (*v).to_owned());
        }
        Config::from_lookup(|n| m.get(n).cloned())
    }

    fn error_for(extra: &[(&str, &str)], var: &str) -> String {
        let e = load(extra).expect_err("should be refused");
        e.0.into_iter()
            .find(|l| l.starts_with(var))
            .unwrap_or_else(|| panic!("no error for {var}"))
    }

    #[test]
    fn defaults_for_every_variable() {
        let c = load(&[]).unwrap();
        assert_eq!(c.base_url, "https://matara.example.com");
        assert_eq!(c.listen, "127.0.0.1:8080".parse().unwrap());
        assert_eq!(c.db_max_connections, 20);
        assert_eq!(c.secret_key.expose().len(), 32);
        assert!(c.password_enabled);
        assert!(c.oidc.is_none());
        assert_eq!(c.default_role, Role::Viewer);
        assert!(c.bootstrap_admin_oidc.is_none() && c.bootstrap_admin_password.is_none());
        assert_eq!(c.session_access_ttl, Duration::from_secs(900));
        assert_eq!(c.session_absolute_ttl, Duration::from_secs(12 * 3600));
        assert_eq!(c.password_min_length, 12);
        assert_eq!(c.signin_max_attempts, 10);
        assert_eq!(c.idempotency_ttl, Duration::from_secs(24 * 3600));
        assert_eq!(c.max_body_bytes, 2_097_152);
        assert_eq!(c.request_timeout, Duration::from_secs(30));
        assert_eq!(c.sse_heartbeat_interval, Duration::from_secs(15));
        assert_eq!(c.stream_poll_interval, Duration::from_secs(5));
        assert_eq!(c.ws_auth_recheck_interval, Duration::from_secs(30));
        assert_eq!(
            (
                c.ws_max_message_bytes,
                c.ws_max_subscriptions,
                c.ws_outbound_queue
            ),
            (2_097_152, 100, 1024)
        );
        assert_eq!(c.log, "info");
        assert_eq!(c.log_format, LogFormat::Json);
        assert!(c.storage.is_none());
        assert_eq!(c.file_max_bytes, 100 * 1024 * 1024);
    }

    const STORAGE: [(&str, &str); 4] = [
        (
            "MATARA_STORAGE_ENDPOINT",
            "http://garage.matara-shared.svc:3900",
        ),
        ("MATARA_STORAGE_BUCKET", "matara-main"),
        ("MATARA_STORAGE_ACCESS_KEY_ID", "GK0123"),
        ("MATARA_STORAGE_SECRET_ACCESS_KEY", "storage-secret-value"),
    ];

    #[test]
    fn storage_is_all_or_nothing() {
        let c = load(&STORAGE).unwrap();
        let s = c.storage.unwrap();
        assert_eq!(s.endpoint, "http://garage.matara-shared.svc:3900");
        assert_eq!(
            (s.region.as_str(), s.bucket.as_str()),
            ("us-east-1", "matara-main")
        );
        let mut with_region = STORAGE.to_vec();
        with_region.push(("MATARA_STORAGE_REGION", "garage"));
        assert_eq!(
            load(&with_region).unwrap().storage.unwrap().region,
            "garage"
        );
        for (missing, (var, _)) in STORAGE.iter().enumerate() {
            let some: Vec<(&str, &str)> = STORAGE
                .iter()
                .enumerate()
                .filter(|(i, _)| *i != missing)
                .map(|(_, v)| *v)
                .collect();
            error_for(&some, var);
        }
        error_for(
            &[("MATARA_STORAGE_REGION", "garage")],
            "MATARA_STORAGE_REGION",
        );
    }

    #[test]
    fn storage_values_are_validated_without_echoing_the_secret() {
        let mut bad = STORAGE.to_vec();
        bad[0] = ("MATARA_STORAGE_ENDPOINT", "garage:3900");
        bad[1] = ("MATARA_STORAGE_BUCKET", "Not_A_Bucket");
        let e = load(&bad).unwrap_err().to_string();
        assert!(e.contains("MATARA_STORAGE_ENDPOINT") && e.contains("MATARA_STORAGE_BUCKET"));
        assert!(!e.contains("storage-secret-value"));
        let c = load(&STORAGE).unwrap();
        assert!(!format!("{c:?}").contains("storage-secret-value"));
        error_for(&[("MATARA_FILE_MAX_BYTES", "0")], "MATARA_FILE_MAX_BYTES");
        assert_eq!(
            load(&[("MATARA_FILE_MAX_BYTES", "1024")])
                .unwrap()
                .file_max_bytes,
            1024
        );
    }

    #[test]
    fn oidc_defaults_when_issuer_is_set() {
        let c = load(&[
            ("MATARA_OIDC_ISSUER", "https://idp.example.com"),
            ("MATARA_OIDC_CLIENT_ID", "id"),
            ("MATARA_OIDC_CLIENT_SECRET", "s3cret"),
        ])
        .unwrap();
        let o = c.oidc.unwrap();
        assert_eq!(
            o.redirect_uri,
            "https://matara.example.com/auth/oidc/callback"
        );
        assert_eq!(o.scopes, ["openid", "email", "profile"]);
        assert_eq!(o.display_name, "single sign-on");
        assert_eq!(o.role_claim, None);
        assert!(o.role_map.is_empty());
        assert_eq!(o.jwks_min_ttl, Duration::from_secs(60));
        assert_eq!(o.jwks_max_ttl, Duration::from_secs(86_400));
        assert_eq!(o.jwks_refetch_interval, Duration::from_secs(10));
        assert_eq!(o.clock_skew, Duration::from_secs(60));
    }

    #[test]
    fn oidc_variables_are_required_once_the_issuer_is_set() {
        let e = load(&[("MATARA_OIDC_ISSUER", "https://idp")]).unwrap_err();
        assert!(e.0.iter().any(|l| l.starts_with("MATARA_OIDC_CLIENT_ID")));
        assert!(
            e.0.iter()
                .any(|l| l.starts_with("MATARA_OIDC_CLIENT_SECRET"))
        );
    }

    #[test]
    fn oidc_scopes_get_openid_and_redirect_must_share_the_origin() {
        let base = [
            ("MATARA_OIDC_ISSUER", "https://idp"),
            ("MATARA_OIDC_CLIENT_ID", "i"),
            ("MATARA_OIDC_CLIENT_SECRET", "s"),
        ];
        let mut v = base.to_vec();
        v.push(("MATARA_OIDC_SCOPES", "email  offline_access"));
        assert_eq!(
            load(&v).unwrap().oidc.unwrap().scopes,
            ["openid", "email", "offline_access"]
        );
        let mut v = base.to_vec();
        v.push(("MATARA_OIDC_REDIRECT_URI", "https://evil.example.com/cb"));
        error_for(&v, "MATARA_OIDC_REDIRECT_URI");
        let mut v = base.to_vec();
        v.push(("MATARA_OIDC_REDIRECT_URI", "https://matara.example.com/cb"));
        assert!(load(&v).is_ok());
    }

    #[test]
    fn role_map() {
        let c = load(&[
            ("MATARA_OIDC_ROLE_CLAIM", "groups"),
            ("MATARA_OIDC_ROLE_MAP", "matara-admins=admin, staff=member"),
            ("MATARA_OIDC_ISSUER", "https://idp"),
            ("MATARA_OIDC_CLIENT_ID", "i"),
            ("MATARA_OIDC_CLIENT_SECRET", "s"),
        ])
        .unwrap();
        assert_eq!(
            c.oidc.unwrap().role_map,
            [
                ("matara-admins".to_owned(), Role::Admin),
                ("staff".to_owned(), Role::Member)
            ]
        );
        error_for(
            &[
                ("MATARA_OIDC_ROLE_MAP", "a=owner"),
                ("MATARA_OIDC_ROLE_CLAIM", "g"),
            ],
            "MATARA_OIDC_ROLE_MAP",
        );
        error_for(
            &[("MATARA_OIDC_ROLE_MAP", "a=admin")],
            "MATARA_OIDC_ROLE_MAP",
        );
        error_for(
            &[
                ("MATARA_OIDC_ROLE_MAP", "nonsense"),
                ("MATARA_OIDC_ROLE_CLAIM", "g"),
            ],
            "MATARA_OIDC_ROLE_MAP",
        );
    }

    #[test]
    fn required_variables() {
        let e = Config::from_lookup(|_| None).unwrap_err();
        for v in ["MATARA_BASE_URL", "DATABASE_URL", "MATARA_SECRET_KEY"] {
            assert!(e.0.iter().any(|l| l.starts_with(v)), "{v}");
        }
        // empty counts as unset
        assert!(load(&[("MATARA_LISTEN", "")]).is_ok());
        error_for(&[("DATABASE_URL", "")], "DATABASE_URL");
    }

    #[test]
    fn base_url_is_an_origin() {
        assert_eq!(
            load(&[("MATARA_BASE_URL", "http://localhost:8080/")])
                .unwrap()
                .base_url,
            "http://localhost:8080"
        );
        for bad in [
            "localhost",
            "ftp://x",
            "https://x/path",
            "https://x?q=1",
            "https://u@x",
            "https://",
        ] {
            error_for(&[("MATARA_BASE_URL", bad)], "MATARA_BASE_URL");
        }
    }

    #[test]
    fn secret_key_rules() {
        error_for(&[("MATARA_SECRET_KEY", "c2hvcnQ")], "MATARA_SECRET_KEY");
        error_for(&[("MATARA_SECRET_KEY", "!!!")], "MATARA_SECRET_KEY");
        // standard alphabet with padding and url-safe both work
        let std = base64::engine::general_purpose::STANDARD.encode([0xfbu8; 40]);
        let url = base64::engine::general_purpose::URL_SAFE.encode([0xfbu8; 40]);
        assert_eq!(
            load(&[("MATARA_SECRET_KEY", &std)])
                .unwrap()
                .secret_key
                .expose(),
            [0xfb; 40]
        );
        assert_eq!(
            load(&[("MATARA_SECRET_KEY", &url)])
                .unwrap()
                .secret_key
                .expose(),
            [0xfb; 40]
        );
    }

    #[test]
    fn numeric_and_duration_bounds() {
        error_for(
            &[("MATARA_DB_MAX_CONNECTIONS", "1")],
            "MATARA_DB_MAX_CONNECTIONS",
        );
        error_for(
            &[("MATARA_PASSWORD_MIN_LENGTH", "7")],
            "MATARA_PASSWORD_MIN_LENGTH",
        );
        error_for(
            &[("MATARA_PASSWORD_MIN_LENGTH", "1025")],
            "MATARA_PASSWORD_MIN_LENGTH",
        );
        error_for(
            &[("MATARA_IDEMPOTENCY_TTL", "23h")],
            "MATARA_IDEMPOTENCY_TTL",
        );
        assert!(load(&[("MATARA_IDEMPOTENCY_TTL", "48h")]).is_ok());
        error_for(
            &[("MATARA_MAX_BODY_BYTES", "1048576")],
            "MATARA_MAX_BODY_BYTES",
        );
        error_for(
            &[("MATARA_SSE_HEARTBEAT_INTERVAL", "31s")],
            "MATARA_SSE_HEARTBEAT_INTERVAL",
        );
        error_for(
            &[
                ("MATARA_SESSION_ACCESS_TTL", "1h"),
                ("MATARA_SESSION_ABSOLUTE_TTL", "30m"),
            ],
            "MATARA_SESSION_ABSOLUTE_TTL",
        );
        error_for(
            &[("MATARA_REQUEST_TIMEOUT", "soon")],
            "MATARA_REQUEST_TIMEOUT",
        );
        error_for(&[("MATARA_LISTEN", "nowhere")], "MATARA_LISTEN");
        error_for(
            &[("MATARA_AUTH_PASSWORD_ENABLED", "yes")],
            "MATARA_AUTH_PASSWORD_ENABLED",
        );
        error_for(&[("MATARA_DEFAULT_ROLE", "owner")], "MATARA_DEFAULT_ROLE");
        error_for(&[("MATARA_LOG_FORMAT", "xml")], "MATARA_LOG_FORMAT");
        error_for(
            &[("MATARA_OIDC_JWKS_MIN_TTL", "2d")],
            "MATARA_OIDC_JWKS_MIN_TTL",
        );
    }

    #[test]
    fn at_least_one_sign_in_strategy_must_be_on() {
        error_for(
            &[("MATARA_AUTH_PASSWORD_ENABLED", "false")],
            "MATARA_AUTH_PASSWORD_ENABLED",
        );
        let oidc = [
            ("MATARA_AUTH_PASSWORD_ENABLED", "false"),
            ("MATARA_OIDC_ISSUER", "https://idp"),
            ("MATARA_OIDC_CLIENT_ID", "i"),
            ("MATARA_OIDC_CLIENT_SECRET", "s"),
        ];
        assert!(load(&oidc).is_ok(), "OIDC alone is fine");
    }

    #[test]
    fn bootstrap_values_are_validated_without_echoing_the_secret() {
        let ok = [
            ("MATARA_BOOTSTRAP_ADMIN_EMAIL", "Root@Example.test"),
            ("MATARA_BOOTSTRAP_ADMIN_PASSWORD", "long enough password"),
        ];
        load(&ok).unwrap();
        for email in [
            "nope",
            "@x.y",
            "a@",
            "a b@x.y",
            "a@b@c",
            &format!("{}@x.y", "a".repeat(320)),
        ] {
            error_for(
                &[("MATARA_BOOTSTRAP_ADMIN_EMAIL", email), ok[1]],
                "MATARA_BOOTSTRAP_ADMIN_EMAIL",
            );
        }
        for pw in ["short", &"p".repeat(1025)] {
            let e = error_for(
                &[ok[0], ("MATARA_BOOTSTRAP_ADMIN_PASSWORD", pw)],
                "MATARA_BOOTSTRAP_ADMIN_PASSWORD",
            );
            assert!(!e.contains(pw), "{e}");
        }
        // the minimum follows MATARA_PASSWORD_MIN_LENGTH
        error_for(
            &[
                ok[0],
                ("MATARA_BOOTSTRAP_ADMIN_PASSWORD", "twelve chars"),
                ("MATARA_PASSWORD_MIN_LENGTH", "20"),
            ],
            "MATARA_BOOTSTRAP_ADMIN_PASSWORD",
        );
    }

    #[test]
    fn bootstrap_pairs() {
        error_for(
            &[("MATARA_BOOTSTRAP_ADMIN_ISSUER", "https://idp")],
            "MATARA_BOOTSTRAP_ADMIN_ISSUER",
        );
        error_for(
            &[("MATARA_BOOTSTRAP_ADMIN_EMAIL", "a@b.c")],
            "MATARA_BOOTSTRAP_ADMIN_EMAIL",
        );
        let c = load(&[
            ("MATARA_BOOTSTRAP_ADMIN_EMAIL", "a@b.c"),
            ("MATARA_BOOTSTRAP_ADMIN_PASSWORD", "long enough password"),
        ])
        .unwrap();
        assert_eq!(c.bootstrap_admin_password.unwrap().0, "a@b.c");
        error_for(
            &[
                ("MATARA_BOOTSTRAP_ADMIN_EMAIL", "a@b.c"),
                ("MATARA_BOOTSTRAP_ADMIN_PASSWORD", "pw"),
                ("MATARA_AUTH_PASSWORD_ENABLED", "false"),
            ],
            "MATARA_BOOTSTRAP_ADMIN_EMAIL",
        );
        let c = load(&[
            ("MATARA_BOOTSTRAP_ADMIN_ISSUER", "https://idp"),
            ("MATARA_BOOTSTRAP_ADMIN_SUB", "abc"),
        ])
        .unwrap();
        assert_eq!(
            c.bootstrap_admin_oidc,
            Some(("https://idp".to_owned(), "abc".to_owned()))
        );
    }

    #[test]
    fn all_problems_are_reported_together_and_secrets_never_print() {
        let e = load(&[
            ("DATABASE_URL", ""),
            ("MATARA_SECRET_KEY", "nope!"),
            ("MATARA_DB_MAX_CONNECTIONS", "0"),
        ])
        .unwrap_err();
        assert_eq!(e.0.len(), 3);
        assert!(!e.to_string().contains("nope!"));
        let c = load(&[]).unwrap();
        let shown = format!("{c:?}");
        assert!(!shown.contains("pw@") && !shown.contains(KEY));
    }
}
