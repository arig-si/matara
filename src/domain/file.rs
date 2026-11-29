use super::{error::FieldError, text::Key};
use std::fmt;

pub const MEDIA_TYPE_MAX: usize = 255;
pub const DEFAULT_MEDIA_TYPE: &str = "application/octet-stream";
pub const SKILL_PATH_MAX: usize = 512;
pub const SKILL_MAIN: &str = "SKILL.md";
pub const STATION_SKILLS_MAX: usize = 100;
/// Skill names in a Revision's `load_on_start`.
pub const LOAD_ON_START_MAX: usize = 25;

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Sha256(String);

impl Sha256 {
    pub fn parse(s: &str) -> Option<Sha256> {
        (s.len() == 64
            && s.bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)))
        .then(|| Sha256(s.to_owned()))
    }

    pub fn of_digest(digest: &[u8]) -> Sha256 {
        Sha256(hex(digest))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn field(pointer: &str, field: &str, s: &str) -> Result<Sha256, FieldError> {
        Sha256::parse(s).ok_or_else(|| {
            FieldError::invalid_format(
                pointer,
                format!("{field} must be 64 lowercase hexadecimal characters"),
            )
        })
    }
}

impl fmt::Display for Sha256 {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

pub fn hex(bytes: &[u8]) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        s.push(DIGITS[usize::from(b >> 4)] as char);
        s.push(DIGITS[usize::from(b & 0x0f)] as char);
    }
    s
}

fn is_token(s: &str) -> bool {
    !s.is_empty()
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"!#$&^_.+-".contains(&b))
}

pub fn media_type(value: Option<&str>) -> Result<String, String> {
    let Some(v) = value.map(str::trim).filter(|v| !v.is_empty()) else {
        return Ok(DEFAULT_MEDIA_TYPE.to_owned());
    };
    if v.len() > MEDIA_TYPE_MAX || !v.bytes().all(|b| (0x20..=0x7e).contains(&b)) {
        return Err(format!(
            "Content-Type must be printable ASCII of at most {MEDIA_TYPE_MAX} characters"
        ));
    }
    let (essence, params) = v.split_once(';').map_or((v, None), |(e, p)| (e, Some(p)));
    let essence = essence.trim().to_ascii_lowercase();
    match essence.split_once('/') {
        Some((t, s)) if is_token(t) && is_token(s) => {}
        _ => return Err("Content-Type must be a media type like text/markdown".to_owned()),
    }
    Ok(match params {
        Some(p) => format!("{essence};{}", p.trim_end()),
        None => essence,
    })
}

pub fn skill_name(pointer: &str, value: &str) -> Result<Key, FieldError> {
    Key::parse(pointer, "name", value)
}

pub fn check_station_skills(names: &[String], errors: &mut Vec<FieldError>) {
    check_skill_names("/skills", names, STATION_SKILLS_MAX, errors);
}

/// A Revision's `load_on_start`: at most 25 skill names, each a Key, none twice. Which skills exist is not checked here: a
/// name may be a Revision Skill or a harness built-in, and the runner skips one the Station lacks.
pub fn check_load_on_start(names: &[String], errors: &mut Vec<FieldError>) {
    check_skill_names("/load_on_start", names, LOAD_ON_START_MAX, errors);
}

fn check_skill_names(at: &str, names: &[String], max: usize, errors: &mut Vec<FieldError>) {
    if names.len() > max {
        errors.push(FieldError::out_of_range(
            at,
            format!("at most {max} skills"),
        ));
        return;
    }
    for (i, n) in names.iter().enumerate() {
        let pointer = format!("{at}/{i}");
        match skill_name(&pointer, n) {
            Err(e) => errors.push(e),
            Ok(_) if names[..i].contains(n) => errors.push(FieldError::invalid_format(
                &pointer,
                "a Skill is listed twice",
            )),
            Ok(_) => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::error::FieldCode;

    #[test]
    fn sha256_is_64_lowercase_hex() {
        let ok = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
        assert_eq!(Sha256::parse(ok).unwrap().as_str(), ok);
        assert!(Sha256::parse(&ok.to_ascii_uppercase()).is_none());
        assert!(Sha256::parse(&ok[1..]).is_none());
        assert!(Sha256::parse(&format!("{}g", &ok[1..])).is_none());
        assert_eq!(hex(&[0x00, 0x0f, 0xa5, 0xff]), "000fa5ff");
    }

    #[test]
    fn media_types() {
        assert_eq!(media_type(None).unwrap(), DEFAULT_MEDIA_TYPE);
        assert_eq!(media_type(Some("  ")).unwrap(), DEFAULT_MEDIA_TYPE);
        assert_eq!(media_type(Some("Text/Markdown")).unwrap(), "text/markdown");
        assert_eq!(
            media_type(Some("text/plain; charset=utf-8")).unwrap(),
            "text/plain; charset=utf-8"
        );
        for bad in ["text", "/plain", "text/", "te xt/plain", "a/b\u{7f}"] {
            assert!(media_type(Some(bad)).is_err(), "{bad:?}");
        }
        assert!(media_type(Some(&format!("a/{}", "b".repeat(300)))).is_err());
    }

    #[test]
    fn station_skills() {
        let mut e = Vec::new();
        check_station_skills(&["review".into(), "deploy-2".into()], &mut e);
        assert!(e.is_empty());
        check_station_skills(&["review".into(), "Bad".into(), "review".into()], &mut e);
        let ptrs: Vec<&str> = e.iter().map(|e| e.pointer.as_str()).collect();
        assert_eq!(ptrs, ["/skills/1", "/skills/2"]);
    }

    #[test]
    fn load_on_start_names_are_keys_listed_once_and_need_not_be_revision_skills() {
        let mut e = Vec::new();
        check_load_on_start(&["floor-services".into(), "loop".into()], &mut e);
        check_load_on_start(&[], &mut e);
        assert!(e.is_empty());
        check_load_on_start(&["loop".into(), "a:b".into(), "loop".into()], &mut e);
        let got: Vec<(&str, FieldCode)> = e.iter().map(|e| (e.pointer.as_str(), e.code)).collect();
        assert_eq!(
            got,
            [
                ("/load_on_start/1", FieldCode::InvalidFormat),
                ("/load_on_start/2", FieldCode::InvalidFormat)
            ]
        );
        let mut e = Vec::new();
        let many: Vec<String> = (0..=LOAD_ON_START_MAX).map(|i| format!("s{i}")).collect();
        check_load_on_start(&many, &mut e);
        assert_eq!(
            (e.len(), e[0].pointer.as_str(), e[0].code),
            (1, "/load_on_start", FieldCode::OutOfRange)
        );
    }
}
