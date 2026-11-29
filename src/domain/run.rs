//! The run record of a Work Item (ADR-0022): what Matara wants of the runner of its supplying Station
//! (`wanted`, worked out here and nowhere else) and what the infrastructure says actually happens (`actual`,
//! reported by the supplying Station's Worker). Matara enforces neither.

use super::work::State;
use time::OffsetDateTime;

/// What Matara wants of the item's runner. Only `wanted` below decides it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Wanted {
    /// An agent of the supplying Station should be working on the item now.
    Running,
    /// The item waits on someone else (its customer, the answer to a Question, more Budget): its agent has nothing
    /// to do, and the infrastructure may park it, but the item is not finished.
    Idle,
    /// The item is finished: nothing needs to run for it again.
    Stopped,
}

impl Wanted {
    pub const ALL: [Wanted; 3] = [Wanted::Running, Wanted::Idle, Wanted::Stopped];

    pub fn as_str(self) -> &'static str {
        match self {
            Wanted::Running => "running",
            Wanted::Idle => "idle",
            Wanted::Stopped => "stopped",
        }
    }

    pub fn parse(s: &str) -> Option<Wanted> {
        Wanted::ALL.into_iter().find(|w| w.as_str() == s)
    }
}

/// Why `wanted` is not `running` (ADR-0023); `None` when it is `running` or `stopped`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WantedReason {
    /// Its supplier waits on the answer to a Question.
    Question,
    /// It waits on its customer (`pushed_back` or `in_review`).
    Customer,
    /// It is `paused`: more Budget is needed.
    Budget,
    /// The runner gave up on it, and nothing but an explicit act starts it again.
    HeldGaveUp,
    /// Its actor crashed [`CRASHES_TO_HOLD`] times in a row since the last explicit act.
    HeldCrashes,
    /// Matara found its runner not responding and asked for a new run [`SILENCES_TO_HOLD`] times in a row since
    /// the last explicit act (ADR-0026).
    HeldNotResponding,
}

impl WantedReason {
    pub fn as_str(self) -> &'static str {
        match self {
            WantedReason::Question => "question",
            WantedReason::Customer => "customer",
            WantedReason::Budget => "budget",
            WantedReason::HeldGaveUp => "held_gave_up",
            WantedReason::HeldCrashes => "held_crashes",
            WantedReason::HeldNotResponding => "held_not_responding",
        }
    }

    pub fn is_held(self) -> bool {
        matches!(
            self,
            WantedReason::HeldGaveUp | WantedReason::HeldCrashes | WantedReason::HeldNotResponding
        )
    }
}

/// What holds an item: the runner gave up on it, its actor crashed too often, or its runner stopped responding too
/// often. A hold is a stored fact (the
/// columns `held_*`), set by [`hold`] and cleared only by an explicit act (see [`hold`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HoldKind {
    GaveUp,
    Crashes,
    NotResponding,
}

impl HoldKind {
    pub fn as_str(self) -> &'static str {
        match self {
            HoldKind::GaveUp => "gave_up",
            HoldKind::Crashes => "crashes",
            HoldKind::NotResponding => "not_responding",
        }
    }

    pub fn parse(s: &str) -> Option<HoldKind> {
        [HoldKind::GaveUp, HoldKind::Crashes, HoldKind::NotResponding]
            .into_iter()
            .find(|k| k.as_str() == s)
    }
}

/// Crashes in a row, since the last explicit act, that hold an item.
pub const CRASHES_TO_HOLD: i32 = 3;

/// New runs Matara asked for because the runner did not respond, in a row since the last explicit act, that hold
/// an item (ADR-0026): the same number as crashes.
pub const SILENCES_TO_HOLD: i32 = 3;

/// A hold and what to tell the reader about it (the session's reason, or what crashed).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Held {
    pub kind: HoldKind,
    pub detail: String,
}

/// What [`hold`] decides from.
#[derive(Debug, Clone)]
pub struct HoldFacts<'a> {
    /// The hold already stored for the item.
    pub stored: Option<Held>,
    /// When the last explicit act (retry, amend, reject or cancel) was; `None` before any.
    pub cleared_at: Option<OffsetDateTime>,
    /// `actual.crashes` at the last explicit act, never above the current count.
    pub crash_base: i32,
    pub crashes: i32,
    pub actual_reason: Option<&'a str>,
    pub session_status: Option<&'a str>,
    pub session_since: Option<OffsetDateTime>,
    pub session_reason: Option<&'a str>,
    /// New runs asked for because the runner did not respond, in a row since the last explicit act (ADR-0026).
    pub silences: i32,
    /// The silence, in seconds, the last of them was judged by.
    pub silent_after: Option<i32>,
}

/// The text a hold carries is at most this long.
pub const HELD_DETAIL_MAX: usize = 2_000;

fn cut(s: String) -> String {
    s.chars().take(HELD_DETAIL_MAX).collect()
}

/// The hold of an item, if any. Once set it stays, whatever the session reports next, until an explicit act
/// clears it (the caller then passes `stored: None` and `cleared_at` as the time of the act). A new hold arises
/// only from:
///
/// - a session `gave_up` reported after the last explicit act (an older report cannot hold it again); or
/// - `actual.crashes` at [`CRASHES_TO_HOLD`] or more above `crash_base`, the count at the last explicit act (so
///   after a retry it takes 3 new crashes in a row, and the operator resetting the count to 0 starts it afresh);
///   or
/// - `silences` at [`SILENCES_TO_HOLD`] or more: Matara asked for a new run that many times in a row because the
///   runner did not respond (the count is Matara's own, set back to 0 by an explicit act).
///
/// Time, an answered Question, a new message and a State change that is not an explicit act (pause, resume) do not
/// enter into it.
pub fn hold(f: &HoldFacts<'_>) -> Option<Held> {
    if let Some(h) = &f.stored {
        return Some(h.clone());
    }
    let after_act = |t: OffsetDateTime| f.cleared_at.is_none_or(|c| t > c);
    if f.session_status == Some(SessionStatus::GaveUp.as_str())
        && f.session_since.is_some_and(after_act)
    {
        return Some(Held {
            kind: HoldKind::GaveUp,
            detail: cut(f.session_reason.unwrap_or("the runner gave up").to_owned()),
        });
    }
    if f.crashes >= f.crash_base.saturating_add(CRASHES_TO_HOLD) {
        let n = f.crashes - f.crash_base;
        let detail = match f.actual_reason {
            Some(r) => format!("crashed {n} times in a row: {r}"),
            None => format!("crashed {n} times in a row"),
        };
        return Some(Held {
            kind: HoldKind::Crashes,
            detail: cut(detail),
        });
    }
    if f.silences >= SILENCES_TO_HOLD {
        return Some(Held {
            kind: HoldKind::NotResponding,
            detail: format!(
                "the runner did not respond {} times in a row, each time for {} s or more",
                f.silences,
                f.silent_after.unwrap_or(60)
            ),
        });
    }
    None
}

/// What the item's runner is wanted to do, from where the item stands: its State, whether its supplier waits on
/// the answer to a Question it asked about the item (`wait: true`, still open), and whether it is held (see
/// [`hold`]); and why it is not `running`.
///
/// A hold decides while the item is `in_handoff` or `in_work` (where an agent would run): `idle`, with reason
/// `held_gave_up` or `held_crashes`, and it stays so until an explicit act. In any other State the State decides,
/// and the hold waits (it shows again when the item is back in `in_work`).
///
/// This is the one place the rule lives; change it here (and see ADR-0022 and ADR-0023 for what a change means
/// for stored values).
pub fn wanted(
    state: State,
    waits_on_question: bool,
    held: Option<HoldKind>,
) -> (Wanted, Option<WantedReason>) {
    use WantedReason as R;
    match state {
        State::Accepted | State::Cancelled => (Wanted::Stopped, None),
        State::InHandoff | State::InWork if held == Some(HoldKind::GaveUp) => {
            (Wanted::Idle, Some(R::HeldGaveUp))
        }
        State::InHandoff | State::InWork if held == Some(HoldKind::Crashes) => {
            (Wanted::Idle, Some(R::HeldCrashes))
        }
        State::InHandoff | State::InWork if held == Some(HoldKind::NotResponding) => {
            (Wanted::Idle, Some(R::HeldNotResponding))
        }
        State::PushedBack | State::InReview => (Wanted::Idle, Some(R::Customer)),
        State::Paused => (Wanted::Idle, Some(R::Budget)),
        State::InHandoff | State::InWork if waits_on_question => (Wanted::Idle, Some(R::Question)),
        State::InHandoff | State::InWork => (Wanted::Running, None),
    }
}

/// What the infrastructure reports actually happens for the item.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Actual {
    /// An agent is up and working on the item.
    Running,
    /// The infrastructure wants to run the item and cannot yet; `waiting_for` names what it waits for.
    Waiting,
    /// The agent is suspended (kept, not running). Called `idle` before ADR-0023.
    Suspended,
    /// Nothing runs for the item (never started, or removed).
    Stopped,
    /// The agent failed; `reason` says how.
    Crashed,
}

impl Actual {
    pub const ALL: [Actual; 5] = [
        Actual::Running,
        Actual::Waiting,
        Actual::Suspended,
        Actual::Stopped,
        Actual::Crashed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Actual::Running => "running",
            Actual::Waiting => "waiting",
            Actual::Suspended => "suspended",
            Actual::Stopped => "stopped",
            Actual::Crashed => "crashed",
        }
    }

    /// The value named `s`. `idle`, the old name of `suspended`, is still accepted for one release, so an operator
    /// that has not changed yet keeps working; it is stored as `suspended`.
    pub fn parse(s: &str) -> Option<Actual> {
        if s == "idle" {
            return Some(Actual::Suspended);
        }
        Actual::ALL.into_iter().find(|a| a.as_str() == s)
    }
}

/// What the runner of the item's supplying Station reports about the session (ADR-0023).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionStatus {
    /// A turn is in flight, or the runner is about to send one.
    Working,
    /// Between turns, nothing pending.
    Idle,
    /// It takes no turn until `until` (or an event): `waiting_for` says what it waits for.
    Waiting,
    /// A turn failed for something other than a model limit; it is sent again at `until`.
    Retrying,
    /// The runner stopped trying, and is about to exit.
    GaveUp,
}

impl SessionStatus {
    pub const ALL: [SessionStatus; 5] = [
        SessionStatus::Working,
        SessionStatus::Idle,
        SessionStatus::Waiting,
        SessionStatus::Retrying,
        SessionStatus::GaveUp,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            SessionStatus::Working => "working",
            SessionStatus::Idle => "idle",
            SessionStatus::Waiting => "waiting",
            SessionStatus::Retrying => "retrying",
            SessionStatus::GaveUp => "gave_up",
        }
    }

    pub fn parse(s: &str) -> Option<SessionStatus> {
        SessionStatus::ALL.into_iter().find(|a| a.as_str() == s)
    }
}

/// At most this many characters in `waiting_for`.
pub const WAITING_FOR_MAX: usize = 200;
/// At most this many characters in `reason`.
pub const REASON_MAX: usize = 2_000;

#[cfg(test)]
mod tests {
    use super::*;

    fn w(st: State, q: bool) -> Wanted {
        wanted(st, q, None).0
    }

    #[test]
    fn wanted_follows_the_state() {
        for st in State::ALL {
            let (v, reason) = wanted(st, false, None);
            let expect = match st {
                State::InHandoff | State::InWork => Wanted::Running,
                State::PushedBack | State::InReview | State::Paused => Wanted::Idle,
                State::Accepted | State::Cancelled => Wanted::Stopped,
            };
            assert_eq!(v, expect, "{st:?}");
            assert_eq!(st.is_terminal(), v == Wanted::Stopped, "{st:?}");
            assert_eq!(reason.is_some(), v == Wanted::Idle, "{st:?}");
        }
    }

    #[test]
    fn a_question_waited_on_makes_a_running_item_idle_and_nothing_else() {
        assert_eq!(
            wanted(State::InWork, true, None),
            (Wanted::Idle, Some(WantedReason::Question))
        );
        assert_eq!(w(State::InHandoff, true), Wanted::Idle);
        for st in [State::Accepted, State::Cancelled] {
            assert_eq!(w(st, true), Wanted::Stopped, "{st:?}");
        }
        for st in [State::PushedBack, State::InReview, State::Paused] {
            assert_eq!(w(st, true), Wanted::Idle, "{st:?}");
        }
    }

    #[test]
    fn the_reasons_name_what_the_item_waits_on() {
        use WantedReason::*;
        assert_eq!(wanted(State::InReview, false, None).1, Some(Customer));
        assert_eq!(wanted(State::PushedBack, false, None).1, Some(Customer));
        assert_eq!(wanted(State::Paused, false, None).1, Some(Budget));
        assert_eq!(wanted(State::InWork, false, None).1, None);
        assert_eq!(wanted(State::Accepted, false, None).1, None);
    }

    #[test]
    fn a_hold_makes_a_running_or_questioning_item_idle_and_the_state_decides_elsewhere() {
        for st in [State::InHandoff, State::InWork] {
            for q in [false, true] {
                assert_eq!(
                    wanted(st, q, Some(HoldKind::GaveUp)),
                    (Wanted::Idle, Some(WantedReason::HeldGaveUp)),
                    "{st:?}"
                );
                assert_eq!(
                    wanted(st, q, Some(HoldKind::Crashes)),
                    (Wanted::Idle, Some(WantedReason::HeldCrashes)),
                    "{st:?}"
                );
            }
        }
        for st in [State::Accepted, State::Cancelled] {
            assert_eq!(
                wanted(st, false, Some(HoldKind::GaveUp)),
                (Wanted::Stopped, None)
            );
        }
        assert_eq!(
            wanted(State::InReview, false, Some(HoldKind::GaveUp)).1,
            Some(WantedReason::Customer)
        );
        assert_eq!(
            wanted(State::Paused, false, Some(HoldKind::Crashes)).1,
            Some(WantedReason::Budget)
        );
        assert!(WantedReason::HeldGaveUp.is_held() && !WantedReason::Question.is_held());
    }

    fn t(secs: i64) -> OffsetDateTime {
        OffsetDateTime::UNIX_EPOCH + time::Duration::seconds(secs)
    }

    fn facts() -> HoldFacts<'static> {
        HoldFacts {
            stored: None,
            cleared_at: None,
            crash_base: 0,
            crashes: 0,
            actual_reason: None,
            session_status: None,
            session_since: None,
            session_reason: None,
            silences: 0,
            silent_after: None,
        }
    }

    #[test]
    fn three_silences_in_a_row_hold() {
        assert_eq!(
            hold(&HoldFacts {
                silences: 2,
                ..facts()
            }),
            None
        );
        let h = hold(&HoldFacts {
            silences: 3,
            ..facts()
        })
        .unwrap();
        assert_eq!(h.kind, HoldKind::NotResponding);
        assert_eq!(
            wanted(State::InWork, false, Some(h.kind)),
            (Wanted::Idle, Some(WantedReason::HeldNotResponding))
        );
        assert!(WantedReason::HeldNotResponding.is_held());
    }

    #[test]
    fn gave_up_holds_with_the_sessions_reason() {
        let h = hold(&HoldFacts {
            session_status: Some("gave_up"),
            session_since: Some(t(10)),
            session_reason: Some("turn 7 failed 3 times"),
            ..facts()
        })
        .unwrap();
        assert_eq!(h.kind, HoldKind::GaveUp);
        assert_eq!(h.detail, "turn 7 failed 3 times");
        for s in ["working", "idle", "waiting", "retrying"] {
            let f = HoldFacts {
                session_status: Some(s),
                session_since: Some(t(10)),
                ..facts()
            };
            assert_eq!(hold(&f), None, "{s}");
        }
    }

    #[test]
    fn a_gave_up_report_from_before_the_last_explicit_act_cannot_hold_again() {
        let f = HoldFacts {
            session_status: Some("gave_up"),
            session_since: Some(t(10)),
            session_reason: Some("x"),
            cleared_at: Some(t(10)),
            ..facts()
        };
        assert_eq!(hold(&f), None, "same instant");
        assert_eq!(
            hold(&HoldFacts {
                cleared_at: Some(t(20)),
                ..f.clone()
            }),
            None
        );
        assert!(
            hold(&HoldFacts {
                cleared_at: Some(t(5)),
                ..f
            })
            .is_some()
        );
    }

    #[test]
    fn three_crashes_in_a_row_since_the_last_act_hold() {
        let f = HoldFacts {
            crashes: 2,
            actual_reason: Some("OOM"),
            ..facts()
        };
        assert_eq!(hold(&f), None);
        let h = hold(&HoldFacts {
            crashes: 3,
            ..f.clone()
        })
        .unwrap();
        assert_eq!(h.kind, HoldKind::Crashes);
        assert_eq!(h.detail, "crashed 3 times in a row: OOM");
        // after an act at 3 crashes it takes 3 more
        let after = HoldFacts {
            crashes: 5,
            crash_base: 3,
            ..f.clone()
        };
        assert_eq!(hold(&after), None);
        assert!(
            hold(&HoldFacts {
                crashes: 6,
                ..after
            })
            .is_some()
        );
    }

    #[test]
    fn a_stored_hold_stays_whatever_the_session_says_now() {
        let stored = Held {
            kind: HoldKind::GaveUp,
            detail: "why".into(),
        };
        for s in [None, Some("working"), Some("idle"), Some("gave_up")] {
            let f = HoldFacts {
                stored: Some(stored.clone()),
                session_status: s,
                session_since: Some(t(99)),
                ..facts()
            };
            assert_eq!(hold(&f), Some(stored.clone()), "{s:?}");
        }
    }

    #[test]
    fn idle_is_an_alias_of_suspended_on_input_only() {
        assert_eq!(Actual::parse("idle"), Some(Actual::Suspended));
        assert_eq!(Actual::Suspended.as_str(), "suspended");
        assert!(Actual::ALL.iter().all(|a| a.as_str() != "idle"));
    }

    #[test]
    fn values_round_trip() {
        for w in Wanted::ALL {
            assert_eq!(Wanted::parse(w.as_str()), Some(w));
        }
        for a in Actual::ALL {
            assert_eq!(Actual::parse(a.as_str()), Some(a));
        }
        for a in SessionStatus::ALL {
            assert_eq!(SessionStatus::parse(a.as_str()), Some(a));
        }
        assert_eq!(Actual::parse("bogus"), None);
        assert_eq!(SessionStatus::parse("suspended"), None);
        assert_eq!(Wanted::parse("waiting"), None);
    }
}
