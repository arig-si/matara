//! Who may read which records, as SQL (SPEC §3.3, domain §8.2). Reads and lists apply these fragments so that a
//! record the principal may not read is absent (404 by id, omitted from lists), by the same rules as
//! `domain::policy`.
//!
//! A fragment is a SQL condition over a Work Item alias plus the values of its placeholders, numbered from
//! `first_param`; the caller appends `values` to its binds in order.

use crate::domain::{
    ids::Uuid,
    principal::{Actor, Principal},
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SqlFragment {
    pub sql: String,
    pub values: Vec<Uuid>,
}

impl SqlFragment {
    fn always() -> Self {
        SqlFragment {
            sql: "TRUE".to_owned(),
            values: Vec::new(),
        }
    }
}

/// The condition for a Work Item row aliased `alias` (a SQL identifier chosen by the caller, never user input).
///
/// - Users and Service Accounts without a Station (viewer+) and the System Actor read every Work Item: `TRUE`.
/// - A Station Worker for S reads `w` iff S supplies it, S requested it, or S supplies a Work Item that verifies it.
///
/// Rejections, Attachments, Spend Reports and History Events are readable iff their Work Item is: join to
/// `work_items` and apply this to it. A Work Order is readable iff its root item is: alias the root row.
pub fn work_item_filter(principal: &Principal, alias: &str, first_param: usize) -> SqlFragment {
    assert!(
        !alias.is_empty()
            && alias
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_'),
        "the alias is a SQL identifier chosen by the caller"
    );
    match &principal.actor {
        Actor::StationWorker { station_id, .. } => {
            let n = first_param;
            SqlFragment {
                sql: format!(
                    "({alias}.supplying_station_id = ${n} OR {alias}.customer_station_id = ${n} OR EXISTS (\
                     SELECT 1 FROM work_item_verifies v JOIN work_items x ON x.id = v.verifier_id \
                     WHERE v.verified_id = {alias}.id AND x.supplying_station_id = ${n}))"
                ),
                values: vec![*station_id],
            }
        }
        Actor::User { .. } | Actor::ServiceAccount { .. } | Actor::System => SqlFragment::always(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::{
        ids::new_id,
        principal::{Credential, Role},
    };

    fn p(actor: Actor) -> Principal {
        Principal {
            actor,
            credential: Credential::Session { id: new_id() },
        }
    }

    #[test]
    fn everyone_but_station_workers_reads_everything() {
        for actor in [
            Actor::User {
                id: new_id(),
                role: Role::Viewer,
            },
            Actor::ServiceAccount {
                id: new_id(),
                role: Role::Member,
            },
            Actor::System,
        ] {
            let f = work_item_filter(&p(actor), "w", 1);
            assert_eq!(f.sql, "TRUE");
            assert!(f.values.is_empty());
        }
    }

    #[test]
    #[should_panic(expected = "SQL identifier")]
    fn an_alias_that_is_not_an_identifier_is_refused() {
        let w = Actor::StationWorker {
            service_account_id: new_id(),
            station_id: new_id(),
            floor_revision_id: new_id(),
        };
        work_item_filter(&p(w), "w; DROP TABLE users", 1);
    }

    #[test]
    fn station_worker_filter_binds_its_station_once() {
        let s = new_id();
        let f = work_item_filter(
            &p(Actor::StationWorker {
                service_account_id: new_id(),
                station_id: s,
                floor_revision_id: new_id(),
            }),
            "wi",
            3,
        );
        assert_eq!(f.values, vec![s]);
        assert!(f.sql.contains("wi.supplying_station_id = $3"));
        assert!(f.sql.contains("wi.customer_station_id = $3"));
        assert!(
            f.sql
                .contains("v.verified_id = wi.id AND x.supplying_station_id = $3")
        );
        assert!(!f.sql.contains("$1") && !f.sql.contains("$4"));
    }
}
