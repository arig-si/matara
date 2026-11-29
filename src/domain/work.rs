//! Work Item rules that need no database (domain §3, §4; SPEC §4): States, current Station, pause/resume
//! predicates and Budget arithmetic.

use super::ids::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    InHandoff,
    PushedBack,
    InWork,
    InReview,
    Paused,
    Accepted,
    Cancelled,
}

impl State {
    pub const ALL: [State; 7] = [
        State::InHandoff,
        State::PushedBack,
        State::InWork,
        State::InReview,
        State::Paused,
        State::Accepted,
        State::Cancelled,
    ];

    pub fn parse(s: &str) -> Option<State> {
        State::ALL.into_iter().find(|k| k.as_str() == s)
    }

    pub fn as_str(self) -> &'static str {
        match self {
            State::InHandoff => "in_handoff",
            State::PushedBack => "pushed_back",
            State::InWork => "in_work",
            State::InReview => "in_review",
            State::Paused => "paused",
            State::Accepted => "accepted",
            State::Cancelled => "cancelled",
        }
    }

    /// The item is finished and never changes State again: `accepted` or `cancelled`.
    pub fn is_terminal(self) -> bool {
        matches!(self, State::Accepted | State::Cancelled)
    }

    /// The customer may amend the item in this State.
    pub fn amendable(self) -> bool {
        matches!(self, State::PushedBack | State::InWork | State::Paused)
    }

    /// The supplier may create children of the item in this State.
    pub fn may_create_children(self) -> bool {
        matches!(self, State::InHandoff | State::PushedBack | State::InWork)
    }
}

/// The Station an item is at (§3.3): its supplier while `in_handoff`, `in_work` or `paused`, its customer while `pushed_back`, `in_review`, `accepted` or `cancelled` (none for a
/// Work Order, whose customer is a User).
pub fn current_station(state: State, supplying: Uuid, customer: Option<Uuid>) -> Option<Uuid> {
    match state {
        State::InHandoff | State::InWork | State::Paused => Some(supplying),
        State::PushedBack | State::InReview | State::Accepted | State::Cancelled => customer,
    }
}

/// Whether another push back is allowed after `used` of `rounds`.
pub fn may_push_back(used: i32, rounds: i32) -> bool {
    used < rounds
}

/// T7: `in_work` with spent ≥ budget.
pub fn should_pause(state: State, spent: i64, budget: i64) -> bool {
    state == State::InWork && spent >= budget
}

/// T8: `paused` with budget > spent.
pub fn should_resume(state: State, spent: i64, budget: i64) -> bool {
    state == State::Paused && budget > spent
}

#[derive(Debug, PartialEq, Eq)]
pub enum BudgetError {
    /// The sum leaves the i64 range.
    Overflow,
    /// The new Budget would be ≤ 0.
    NotPositive,
}

/// `budget + delta`, which MUST stay representable and > 0.
pub fn new_budget(budget: i64, delta: i64) -> Result<i64, BudgetError> {
    let n = budget.checked_add(delta).ok_or(BudgetError::Overflow)?;
    if n > 0 {
        Ok(n)
    } else {
        Err(BudgetError::NotPositive)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn current_station_follows_state() {
        let (s, r) = (Uuid::from_u128(1), Uuid::from_u128(2));
        for st in [State::InHandoff, State::InWork, State::Paused] {
            assert_eq!(current_station(st, s, Some(r)), Some(s));
        }
        for st in [
            State::PushedBack,
            State::InReview,
            State::Accepted,
            State::Cancelled,
        ] {
            assert_eq!(current_station(st, s, Some(r)), Some(r));
            assert_eq!(current_station(st, s, None), None, "a Work Order has none");
        }
    }

    #[test]
    fn pause_and_resume_predicates() {
        assert!(should_pause(State::InWork, 10, 10) && !should_pause(State::InWork, 9, 10));
        for st in [
            State::InHandoff,
            State::PushedBack,
            State::InReview,
            State::Accepted,
            State::Cancelled,
            State::Paused,
        ] {
            assert!(!should_pause(st, 99, 1), "{st:?} is never paused");
        }
        assert!(should_resume(State::Paused, 9, 10) && !should_resume(State::Paused, 10, 10));
        assert!(!should_resume(State::InWork, 0, 10));
    }

    #[test]
    fn budget_arithmetic_never_wraps() {
        assert_eq!(new_budget(100, -40), Ok(60));
        assert_eq!(new_budget(100, -100), Err(BudgetError::NotPositive));
        assert_eq!(new_budget(i64::MAX, 1), Err(BudgetError::Overflow));
        assert_eq!(new_budget(1, i64::MIN), Err(BudgetError::NotPositive));
        assert_eq!(new_budget(i64::MAX, -1), Ok(i64::MAX - 1));
    }

    #[test]
    fn handoff_rules() {
        assert!(may_push_back(0, 5) && may_push_back(4, 5) && !may_push_back(5, 5));
        assert!(!may_push_back(0, 0));
        assert!(!State::InHandoff.amendable() && !State::InReview.amendable());
        assert!(State::PushedBack.amendable() && State::InWork.amendable());
        assert!(!State::InReview.may_create_children() && !State::Paused.may_create_children());
    }

    #[test]
    fn a_cancelled_item_is_finished() {
        for st in State::ALL {
            assert_eq!(
                st.is_terminal(),
                matches!(st, State::Accepted | State::Cancelled),
                "{st:?}"
            );
        }
        let c = State::Cancelled;
        assert!(!c.amendable() && !c.may_create_children());
        assert!(!should_resume(c, 0, 10));
    }

    #[test]
    fn states_round_trip() {
        for s in State::ALL {
            assert_eq!(State::parse(s.as_str()), Some(s));
        }
        assert_eq!(State::parse("done"), None);
        assert_eq!(State::parse("queued_for_work"), None);
    }
}
