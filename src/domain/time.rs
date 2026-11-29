//! Timestamps on the wire: RFC 3339 UTC with exactly 6 fractional digits and `Z` (SPEC §1.1).

use time::{OffsetDateTime, format_description::FormatItem, macros::format_description};

const FORMAT: &[FormatItem<'static>] =
    format_description!("[year]-[month]-[day]T[hour]:[minute]:[second].[subsecond digits:6]Z");

pub fn format(t: OffsetDateTime) -> String {
    t.to_offset(time::UtcOffset::UTC)
        .format(FORMAT)
        .expect("a UTC timestamp is formattable")
}

#[cfg(test)]
mod tests {
    use super::*;
    use time::macros::datetime;

    #[test]
    fn six_digits_and_z() {
        assert_eq!(
            format(datetime!(2026-11-21 10:00:00 UTC)),
            "2026-11-21T10:00:00.000000Z"
        );
        assert_eq!(
            format(datetime!(2026-11-21 12:00:00.123456789 +2)),
            "2026-11-21T10:00:00.123456Z"
        );
    }
}
