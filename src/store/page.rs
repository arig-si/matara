//! Keyset pagination (ADR-0005). The cursor is base64url (no padding) of `{"v":1,"k":[…],"f":"<16 hex>"}` where
//! `k` holds the sort-key values of the last row and `f` binds the filter set. Cursors are opaque and unsigned;
//! their values only ever reach SQL as bound parameters.

use crate::http::problem::ApiError;
use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

const ENGINE: base64::engine::GeneralPurpose = base64::engine::general_purpose::URL_SAFE_NO_PAD;

#[derive(Serialize, Deserialize)]
struct Cursor {
    v: u8,
    k: Vec<Value>,
    f: String,
}

/// A page of a collection: `{ "data": [...], "next_cursor": string | null }`.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Paged<T> {
    pub data: Vec<T>,
    pub next_cursor: Option<String>,
}

/// First 16 hex characters of SHA-256 over the canonical filter set: `name=value` pairs of the filters that are
/// present (absent filters are not passed), sorted by name, and the collection's order name.
pub fn filter_hash(order: &str, filters: &[(&str, &str)]) -> String {
    let mut pairs: Vec<(&str, &str)> = filters.to_vec();
    pairs.sort_unstable();
    let mut h = Sha256::new();
    h.update((order.len() as u64).to_le_bytes());
    h.update(order.as_bytes());
    for (k, v) in pairs {
        for part in [k, v] {
            h.update((part.len() as u64).to_le_bytes());
            h.update(part.as_bytes());
        }
    }
    h.finalize()[..8]
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

pub fn encode(keys: Vec<Value>, filter: &str) -> String {
    let c = Cursor {
        v: 1,
        k: keys,
        f: filter.to_owned(),
    };
    ENGINE.encode(serde_json::to_vec(&c).expect("a cursor is plain JSON"))
}

/// The sort-key values in a cursor, or `400 invalid_cursor` (malformed, wrong version, other filters or order).
pub fn decode(cursor: &str, filter: &str) -> Result<Vec<Value>, ApiError> {
    let bytes = ENGINE
        .decode(cursor)
        .map_err(|_| ApiError::invalid_cursor())?;
    let c: Cursor = serde_json::from_slice(&bytes).map_err(|_| ApiError::invalid_cursor())?;
    if c.v != 1 || c.f != filter {
        return Err(ApiError::invalid_cursor());
    }
    Ok(c.k)
}

/// The values of the request's cursor, if any, for `filter`.
pub fn after(
    page: &crate::http::extract::Page,
    filter: &str,
) -> Result<Option<Vec<Value>>, ApiError> {
    page.after.as_deref().map(|c| decode(c, filter)).transpose()
}

/// Turn the `limit + 1` rows fetched into a page: drop the extra row and make the cursor from the last kept one.
pub fn finish<T>(
    mut rows: Vec<T>,
    limit: u32,
    filter: &str,
    keys_of: impl Fn(&T) -> Vec<Value>,
) -> Paged<T> {
    let limit = limit as usize;
    let more = rows.len() > limit;
    rows.truncate(limit);
    let next_cursor = if more {
        rows.last().map(|r| encode(keys_of(r), filter))
    } else {
        None
    };
    Paged {
        data: rows,
        next_cursor,
    }
}

/// How many rows to fetch for a page of `limit`.
pub fn fetch_size(limit: u32) -> i64 {
    i64::from(limit) + 1
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::error::Code;
    use serde_json::json;

    #[test]
    fn round_trip() {
        let f = filter_hash("created_desc", &[("state", "queued")]);
        let c = encode(
            vec![json!("2026-11-21T10:00:00.000000Z"), json!("id-1")],
            &f,
        );
        assert!(!c.contains('=') && !c.contains('+') && !c.contains('/'));
        assert_eq!(
            decode(&c, &f).unwrap(),
            vec![json!("2026-11-21T10:00:00.000000Z"), json!("id-1")]
        );
    }

    #[test]
    fn filter_binding() {
        let a = filter_hash("o", &[("state", "queued"), ("station", "x")]);
        assert_eq!(
            a,
            filter_hash("o", &[("station", "x"), ("state", "queued")]),
            "order of filters is irrelevant"
        );
        assert_eq!(a.len(), 16);
        assert_ne!(
            a,
            filter_hash("o", &[("state", "paused"), ("station", "x")])
        );
        assert_ne!(
            a,
            filter_hash("p", &[("state", "queued"), ("station", "x")]),
            "other order"
        );
        assert_ne!(
            filter_hash("o", &[("a", "b=c")]),
            filter_hash("o", &[("a=b", "c")])
        );
        let c = encode(vec![json!(1)], &a);
        let e = decode(&c, &filter_hash("o", &[])).unwrap_err();
        assert_eq!((e.code, e.status), (Code::InvalidCursor, 400));
    }

    #[test]
    fn malformed_cursors_are_refused() {
        let f = filter_hash("o", &[]);
        for bad in [
            "",
            "!!!",
            "e30",
            &ENGINE.encode("not json"),
            &ENGINE.encode(r#"{"v":2,"k":[],"f":""}"#),
        ] {
            assert_eq!(
                decode(bad, &f).unwrap_err().code,
                Code::InvalidCursor,
                "{bad}"
            );
        }
        let wrong_version = ENGINE.encode(format!(r#"{{"v":2,"k":[],"f":"{f}"}}"#));
        assert!(decode(&wrong_version, &f).is_err());
    }

    #[test]
    fn finish_uses_the_extra_row_to_know_there_is_more() {
        let rows: Vec<i64> = (1..=4).collect();
        let p = finish(rows, 3, "f", |r| vec![json!(r)]);
        assert_eq!(p.data, [1, 2, 3]);
        assert_eq!(
            decode(&p.next_cursor.unwrap(), "f").unwrap(),
            vec![json!(3)]
        );
        let p = finish(vec![1, 2, 3], 3, "f", |r| vec![json!(r)]);
        assert_eq!(p.data.len(), 3);
        assert!(p.next_cursor.is_none());
        let p = finish::<i64>(vec![], 3, "f", |r| vec![json!(r)]);
        assert!(p.data.is_empty() && p.next_cursor.is_none());
    }

    #[test]
    fn page_is_serialized_with_data_and_next_cursor() {
        let p = Paged {
            data: vec![1],
            next_cursor: None,
        };
        assert_eq!(
            serde_json::to_value(&p).unwrap(),
            json!({"data": [1], "next_cursor": null})
        );
    }
}
