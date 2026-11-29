//! `/assets/{path}`: the committed bundle (`assets/dist`, built from `assets/src` by `npm run build`), embedded
//! with rust-embed. File names carry a content hash, so responses are immutable-cached for a year.

use axum::{
    extract::Path,
    http::{StatusCode, header},
    response::{IntoResponse, Response},
};
use rust_embed::RustEmbed;
use std::{collections::HashMap, sync::OnceLock};

#[derive(RustEmbed)]
#[folder = "assets/dist/"]
struct Dist;

/// Logical name (`matara.css`) to hashed name, from `manifest.json`.
fn manifest() -> &'static HashMap<String, String> {
    static M: OnceLock<HashMap<String, String>> = OnceLock::new();
    M.get_or_init(|| {
        let f = Dist::get("manifest.json").expect("assets/dist/manifest.json is embedded");
        serde_json::from_slice(&f.data).expect("manifest.json maps names to names")
    })
}

/// The URL of an asset by logical name.
pub fn url(logical: &str) -> String {
    let hashed = manifest().get(logical).map_or(logical, String::as_str);
    format!("/assets/{hashed}")
}

pub async fn serve(Path(path): Path<String>) -> Response {
    // only the hashed files of the manifest are served, not the manifest itself
    let known = manifest().values().any(|v| *v == path);
    let Some(file) = known.then(|| Dist::get(&path)).flatten() else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let ctype = match path.rsplit('.').next() {
        Some("css") => "text/css; charset=utf-8",
        Some("js") => "text/javascript; charset=utf-8",
        _ => "application/octet-stream",
    };
    (
        [
            (header::CONTENT_TYPE, ctype),
            (header::CACHE_CONTROL, "public, max-age=31536000, immutable"),
        ],
        file.data.into_owned(),
    )
        .into_response()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn logical_names_resolve_to_embedded_hashed_files() {
        for logical in ["matara.css", "copy.js"] {
            let u = url(logical);
            assert_ne!(
                u,
                format!("/assets/{logical}"),
                "{logical} is in the manifest"
            );
            assert!(Dist::get(u.trim_start_matches("/assets/")).is_some());
        }
    }
}
