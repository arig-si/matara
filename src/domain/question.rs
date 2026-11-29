use super::{ids::Uuid, principal::Actor};

pub const TEXT_MAX: usize = 20_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Party {
    Station(Uuid),
    User(Uuid),
    ServiceAccount(Uuid),
}

impl Party {
    pub fn kind(self) -> &'static str {
        match self {
            Party::Station(_) => "station",
            Party::User(_) => "user",
            Party::ServiceAccount(_) => "service_account",
        }
    }

    pub fn id(self) -> Uuid {
        match self {
            Party::Station(id) | Party::User(id) | Party::ServiceAccount(id) => id,
        }
    }

    pub fn from_parts(kind: &str, id: Uuid) -> Option<Party> {
        match kind {
            "station" => Some(Party::Station(id)),
            "user" => Some(Party::User(id)),
            "service_account" => Some(Party::ServiceAccount(id)),
            _ => None,
        }
    }

    pub fn is(self, actor: &Actor) -> bool {
        match (self, actor) {
            (Party::Station(s), Actor::StationWorker { station_id, .. }) => s == *station_id,
            (Party::User(u), Actor::User { id, .. }) => u == *id,
            (Party::ServiceAccount(a), Actor::ServiceAccount { id, .. }) => a == *id,
            _ => false,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QuestionState {
    Open,
    Answered,
    Closed,
}

impl QuestionState {
    pub const ALL: [QuestionState; 3] = [
        QuestionState::Open,
        QuestionState::Answered,
        QuestionState::Closed,
    ];

    pub fn parse(s: &str) -> Option<QuestionState> {
        QuestionState::ALL.into_iter().find(|k| k.as_str() == s)
    }

    pub fn as_str(self) -> &'static str {
        match self {
            QuestionState::Open => "open",
            QuestionState::Answered => "answered",
            QuestionState::Closed => "closed",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Direction {
    ToCustomer,
    ToSupplier,
}

pub fn direction(
    asker_station: Uuid,
    supplying_station: Uuid,
    customer_station: Option<Uuid>,
) -> Option<Direction> {
    if asker_station == supplying_station {
        Some(Direction::ToCustomer)
    } else if customer_station == Some(asker_station) {
        Some(Direction::ToSupplier)
    } else {
        None
    }
}

pub fn work_order_party(
    customer_user: Option<Uuid>,
    submitted_by_user: Option<Uuid>,
    submitted_by_service_account: Option<Uuid>,
) -> Option<Party> {
    customer_user
        .or(submitted_by_user)
        .map(Party::User)
        .or(submitted_by_service_account.map(Party::ServiceAccount))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::{ids::new_id, principal::Role};

    #[test]
    fn questions_the_supplier_asks_its_customer_and_the_customer_asks_its_supplier() {
        let (sup, req, other) = (new_id(), new_id(), new_id());
        assert_eq!(direction(sup, sup, Some(req)), Some(Direction::ToCustomer));
        assert_eq!(direction(req, sup, Some(req)), Some(Direction::ToSupplier));
        assert_eq!(direction(other, sup, Some(req)), None);
        assert_eq!(direction(sup, sup, None), Some(Direction::ToCustomer));
        assert_eq!(direction(req, sup, None), None);
    }

    #[test]
    fn questions_a_work_orders_customer_is_its_customer_user_else_its_submitter() {
        let (r, u, a) = (new_id(), new_id(), new_id());
        assert_eq!(
            work_order_party(Some(r), Some(u), None),
            Some(Party::User(r))
        );
        assert_eq!(work_order_party(None, Some(u), None), Some(Party::User(u)));
        assert_eq!(
            work_order_party(None, None, Some(a)),
            Some(Party::ServiceAccount(a))
        );
        assert_eq!(work_order_party(None, None, None), None);
    }

    #[test]
    fn questions_only_the_party_asked_is_that_party() {
        let s = new_id();
        let w = Actor::StationWorker {
            service_account_id: new_id(),
            station_id: s,
            floor_revision_id: new_id(),
        };
        assert!(Party::Station(s).is(&w));
        assert!(!Party::Station(new_id()).is(&w));
        let u = new_id();
        let user = Actor::User {
            id: u,
            role: Role::Owner,
        };
        assert!(Party::User(u).is(&user));
        assert!(!Party::User(new_id()).is(&user));
        assert!(!Party::ServiceAccount(u).is(&user));
        assert!(!Party::User(u).is(&Actor::System));
        for p in [Party::Station(s), Party::User(u), Party::ServiceAccount(u)] {
            assert_eq!(Party::from_parts(p.kind(), p.id()), Some(p));
        }
        for st in QuestionState::ALL {
            assert_eq!(QuestionState::parse(st.as_str()), Some(st));
        }
    }
}
