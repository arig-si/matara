use super::error::{FieldCode, FieldError};

pub const NAME_MAX: usize = 63;

pub fn check_name(pointer: &str, name: &str) -> Result<(), FieldError> {
    let ok = !name.is_empty()
        && name.len() <= NAME_MAX
        && name.as_bytes()[0].is_ascii_alphanumeric()
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
    if ok {
        Ok(())
    } else {
        Err(FieldError::new(
            pointer,
            FieldCode::InvalidFormat,
            format!(
                "name must be letters, digits, - and _, start with a letter or digit, and be at most {NAME_MAX} characters"
            ),
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_plain() {
        for ok in ["app", "A1", "my-repo_2", &"a".repeat(63)] {
            assert!(check_name("/name", ok).is_ok(), "{ok}");
        }
        for bad in ["", "-a", "_a", "a.git", "a/b", "a b", &"a".repeat(64), "é"] {
            assert!(check_name("/name", bad).is_err(), "{bad}");
        }
    }
}
