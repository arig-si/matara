//! Floor grants (ADR-0024): an admin grants a Service Account with a role one Floor, for one purpose, so the
//! infrastructure that runs or serves the Floor's Stations connects to Matara with its own identity.

use super::principal::Scope;

/// What a Service Account is granted a Floor for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Purpose {
    /// It runs the Floor's Stations: it reads which Work Items should have a runner and reports their `actual`.
    Runs,
    /// It serves the Floor's runners: it gets Station Worker tokens for any Station of the Floor.
    Serves,
}

impl Purpose {
    pub const ALL: [Purpose; 2] = [Purpose::Runs, Purpose::Serves];

    pub fn parse(s: &str) -> Option<Purpose> {
        Purpose::ALL.into_iter().find(|p| p.as_str() == s)
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Purpose::Runs => "runs",
            Purpose::Serves => "serves",
        }
    }

    /// The scope a token of the granted account needs to use the grant.
    pub fn scope(self) -> Scope {
        match self {
            Purpose::Runs => Scope::RunsReport,
            Purpose::Serves => Scope::StationsServe,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn purposes_round_trip_and_name_their_scope() {
        for p in Purpose::ALL {
            assert_eq!(Purpose::parse(p.as_str()), Some(p));
        }
        assert_eq!(Purpose::parse("owns"), None);
        assert_eq!(Purpose::Runs.scope(), Scope::RunsReport);
        assert_eq!(Purpose::Serves.scope(), Scope::StationsServe);
    }
}
