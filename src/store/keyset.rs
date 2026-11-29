//! Typed reading of cursor key values (the values of `store::page`'s cursor), shared by the collections whose sort
//! keys are `(text, id)` or `(id, int, text, id)`. A cursor of the wrong shape is `400 invalid_cursor`.

use crate::{
    domain::ids::{Uuid, parse_id},
    http::problem::ApiError,
};
use serde_json::Value;

fn text(v: &Value) -> Result<String, ApiError> {
    v.as_str()
        .map(str::to_owned)
        .ok_or_else(ApiError::invalid_cursor)
}

fn id(v: &Value) -> Result<Uuid, ApiError> {
    v.as_str()
        .and_then(parse_id)
        .ok_or_else(ApiError::invalid_cursor)
}

fn int(v: &Value) -> Result<i64, ApiError> {
    v.as_i64().ok_or_else(ApiError::invalid_cursor)
}

/// `[name, id]`.
pub fn name_id(after: Option<Vec<Value>>) -> Result<Option<(String, Uuid)>, ApiError> {
    match after.as_deref() {
        None => Ok(None),
        Some([n, i]) => Ok(Some((text(n)?, id(i)?))),
        Some(_) => Err(ApiError::invalid_cursor()),
    }
}

/// `[owner id, position, name, id]` (Station Groups and Stations of a Revision).
pub fn owner_position_name_id(
    after: Option<Vec<Value>>,
) -> Result<Option<(Uuid, i32, String, Uuid)>, ApiError> {
    match after.as_deref() {
        None => Ok(None),
        Some([o, p, n, i]) => Ok(Some((
            id(o)?,
            i32::try_from(int(p)?).map_err(|_| ApiError::invalid_cursor())?,
            text(n)?,
            id(i)?,
        ))),
        Some(_) => Err(ApiError::invalid_cursor()),
    }
}

/// `[owner id, name, id]` (Skills of a Revision).
pub fn owner_name_id(after: Option<Vec<Value>>) -> Result<Option<(Uuid, String, Uuid)>, ApiError> {
    match after.as_deref() {
        None => Ok(None),
        Some([o, n, i]) => Ok(Some((id(o)?, text(n)?, id(i)?))),
        Some(_) => Err(ApiError::invalid_cursor()),
    }
}

/// `[floor name, floor id, number]` (Floor Revisions).
pub fn floor_number(after: Option<Vec<Value>>) -> Result<Option<(String, Uuid, i32)>, ApiError> {
    match after.as_deref() {
        None => Ok(None),
        Some([n, f, num]) => Ok(Some((
            text(n)?,
            id(f)?,
            i32::try_from(int(num)?).map_err(|_| ApiError::invalid_cursor())?,
        ))),
        Some(_) => Err(ApiError::invalid_cursor()),
    }
}
