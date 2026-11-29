//! Money: whole nanodollars in `i64` (domain §1.17, ADR-0013).
//!
//! Input is a JSON integer or a digit string, read without floats. Fractions, exponents and out-of-range
//! values are refused. `-0` is refused (serde_json reads it as a float). Output is a digit string.
//! `serde_json`'s `arbitrary_precision` feature MUST stay off: it breaks `flatten` and `untagged`.

use serde::de::{self, Deserializer, Visitor};
use std::fmt;

/// Marker in the serde error messages so the HTTP layer can pick the Problem sub-code.
pub const OUT_OF_RANGE_MSG: &str = "nanodollar out of i64 range";

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Nano(pub i64);

impl Nano {
    pub fn checked_add(self, other: Nano) -> Option<Nano> {
        self.0.checked_add(other.0).map(Nano)
    }
}

struct NanoVisitor;

impl Visitor<'_> for NanoVisitor {
    type Value = Nano;

    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("a whole number of nanodollars as a digit string or JSON integer")
    }

    fn visit_i64<E: de::Error>(self, v: i64) -> Result<Nano, E> {
        Ok(Nano(v))
    }

    fn visit_u64<E: de::Error>(self, v: u64) -> Result<Nano, E> {
        i64::try_from(v)
            .map(Nano)
            .map_err(|_| E::custom(OUT_OF_RANGE_MSG))
    }

    // serde_json calls visit_f64 for any token with '.', 'e' or 'E', and for integers beyond the i64/u64 range.
    fn visit_f64<E: de::Error>(self, _: f64) -> Result<Nano, E> {
        Err(E::custom(
            "nanodollar must be an integer literal (no fraction or exponent) within i64",
        ))
    }

    fn visit_str<E: de::Error>(self, s: &str) -> Result<Nano, E> {
        let digits = s.strip_prefix('-').unwrap_or(s);
        if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
            return Err(E::custom("nanodollar string must be digits"));
        }
        s.parse::<i64>()
            .map(Nano)
            .map_err(|_| E::custom(OUT_OF_RANGE_MSG))
    }
}

impl<'de> serde::Deserialize<'de> for Nano {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        d.deserialize_any(NanoVisitor)
    }
}

impl serde::Serialize for Nano {
    fn serialize<S: serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.collect_str(&self.0)
    }
}

impl fmt::Display for Nano {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.fmt(f)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(serde::Deserialize, Debug)]
    struct Body {
        amount_nano: Nano,
    }
    #[derive(serde::Deserialize, Debug)]
    #[serde(untagged)]
    enum Either {
        A(Body),
    }
    #[derive(serde::Deserialize, Debug)]
    struct Flat {
        #[serde(flatten)]
        b: Body,
    }

    fn parse(s: &str) -> Result<i64, String> {
        serde_json::from_str::<Body>(&format!(r#"{{"amount_nano":{s}}}"#))
            .map(|b| b.amount_nano.0)
            .map_err(|e| e.to_string())
    }

    #[test]
    fn accepts_integers_and_digit_strings() {
        assert_eq!(parse("42"), Ok(42));
        assert_eq!(parse(r#""42""#), Ok(42));
        assert_eq!(parse("9223372036854775807"), Ok(i64::MAX));
        assert_eq!(parse("-9223372036854775808"), Ok(i64::MIN));
        assert_eq!(parse(r#""-5""#), Ok(-5));
        // above 2^53: exact, no float detour
        assert_eq!(parse("9007199254740993"), Ok(9_007_199_254_740_993));
    }

    #[test]
    fn refuses_fractions_exponents_and_out_of_range() {
        for s in [
            "42.0",
            "4.2e1",
            "4E1",
            "1e0",
            "-0",
            "9223372036854775808",
            "-9223372036854775809",
            "99999999999999999999999",
            r#""42.0""#,
            r#""""#,
            r#""+1""#,
            r#"" 1""#,
            r#""1e3""#,
            r#""9223372036854775808""#,
            "null",
            "true",
        ] {
            assert!(parse(s).is_err(), "{s} should be refused");
        }
    }

    #[test]
    fn out_of_range_is_marked() {
        assert!(
            parse("9223372036854775808")
                .unwrap_err()
                .contains(OUT_OF_RANGE_MSG)
        );
        assert!(
            parse(r#""9223372036854775808""#)
                .unwrap_err()
                .contains(OUT_OF_RANGE_MSG)
        );
    }

    #[test]
    fn works_inside_untagged_and_flatten() {
        let e = serde_json::from_str::<Either>(r#"{"amount_nano":9007199254740993}"#).unwrap();
        let Either::A(b) = e;
        assert_eq!(b.amount_nano.0, 9_007_199_254_740_993);
        let f = serde_json::from_str::<Flat>(r#"{"amount_nano":9007199254740993}"#).unwrap();
        assert_eq!(f.b.amount_nano.0, 9_007_199_254_740_993);
        assert!(serde_json::from_str::<Either>(r#"{"amount_nano":42.0}"#).is_err());
        assert!(serde_json::from_str::<Flat>(r#"{"amount_nano":42.0}"#).is_err());
    }

    #[test]
    fn serializes_as_digit_string() {
        assert_eq!(serde_json::to_string(&Nano(-7)).unwrap(), r#""-7""#);
        assert_eq!(
            serde_json::to_string(&Nano(i64::MAX)).unwrap(),
            r#""9223372036854775807""#
        );
    }

    #[test]
    fn addition_is_checked() {
        assert_eq!(Nano(1).checked_add(Nano(2)), Some(Nano(3)));
        assert_eq!(Nano(i64::MAX).checked_add(Nano(1)), None);
    }
}
