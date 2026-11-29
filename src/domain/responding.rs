//! Whether a runner responds (ADR-0026): the one rule, on one clock (Matara's), about one fact. Each runner sends
//! Matara a heartbeat through its Floor's floor-services, and floor-services sends one of its own. Matara alone
//! decides from what it heard that a runner it should hear has gone silent; nobody else judges it.

use time::{Duration, OffsetDateTime};

/// The times of the rule, all from one setting: how long a runner may be silent (`MATARA_RUNNER_SILENT_AFTER`,
/// 60 s by default). The others follow from it so the rule stays one clock: a new run has twice as long to be
/// first heard; a Floor's floor-services is down after a third of it (20 s; it beats every 5 s); silences in a row
/// are forgotten after ten times it of a run heard throughout; Matara sweeps every twelfth of it (5 s).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Times {
    /// A runner not heard for this long is not responding.
    pub silent_after: Duration,
}

impl Default for Times {
    fn default() -> Self {
        Times {
            silent_after: Duration::seconds(60),
        }
    }
}

impl Times {
    /// A new run is given this long from when the operator reported it `running` before its silence counts: the
    /// container has to start and the runner to reach floor-services (it beats from then on, before it prepares
    /// its Skills).
    pub fn start_allowance(self) -> Duration {
        self.silent_after * 2
    }
    /// A Floor's floor-services not heard for this long is down: every runner of the Floor talks to Matara
    /// through it, so while it is down their silence says nothing about them.
    pub fn link_silent_after(self) -> Duration {
        self.silent_after / 3
    }
    /// A run heard throughout this long since it started sets the count of silences in a row back to 0.
    pub fn silences_forgotten(self) -> Duration {
        self.silent_after * 10
    }
    /// How often Matara applies the rule.
    pub fn sweep_every(self) -> Duration {
        self.silent_after / 12
    }

    /// Whether Matara hears the Floor's floor-services now: heard within [`Times::link_silent_after`].
    pub fn link_up(self, heard_at: Option<OffsetDateTime>, now: OffsetDateTime) -> bool {
        heard_at.is_some_and(|h| now - h <= self.link_silent_after())
    }
}

/// What the rule reads of one Work Item and its Floor, all as Matara has it.
#[derive(Debug, Clone)]
pub struct Facts<'a> {
    pub wanted: &'a str,
    /// Held (any hold): Matara wants nothing of its runner.
    pub held: bool,
    pub actual: Option<&'a str>,
    /// When `actual` last changed.
    pub actual_since: Option<OffsetDateTime>,
    pub actual_run: i32,
    /// The lowest run Matara wants; above `actual_run` while a new run it asked for is not started yet.
    pub wanted_run: i32,
    /// When Matara last heard the runner's heartbeat.
    pub heard_at: Option<OffsetDateTime>,
    /// When Matara last heard the Floor's floor-services, and since when without a gap.
    pub link_heard_at: Option<OffsetDateTime>,
    pub link_up_since: Option<OffsetDateTime>,
}

/// The verdict on one Work Item's runner.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    /// Nothing is expected of a runner now (not wanted running, not reported running, held, or a new run already
    /// asked for), or the Floor's floor-services is down so its runners cannot be heard: no judgement.
    NotJudged,
    Responding,
    /// Silent since `heard_at` (or never heard): Matara asks for a new run.
    NotResponding,
}

/// The rule. A runner is judged only while Matara wants it running, the operator reports it running, it is not
/// held, no new run is asked for yet, and the Floor's floor-services is heard. It is not responding once Matara has
/// heard nothing from it for `silent_after`, counted from the latest of its last heartbeat, the start of its run
/// plus the start allowance less `silent_after`, and the time floor-services was heard again after a gap (so every
/// runner of the Floor gets a fresh allowance when the link comes back).
pub fn judge(t: Times, f: &Facts<'_>, now: OffsetDateTime) -> Verdict {
    if f.wanted != "running"
        || f.held
        || f.actual != Some("running")
        || f.wanted_run > f.actual_run
        || !t.link_up(f.link_heard_at, now)
    {
        return Verdict::NotJudged;
    }
    let from = [
        f.heard_at,
        f.actual_since
            .map(|s| s + (t.start_allowance() - t.silent_after)),
        f.link_up_since,
    ]
    .into_iter()
    .flatten()
    .max();
    match from {
        Some(from) if now - from <= t.silent_after => Verdict::Responding,
        _ => Verdict::NotResponding,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn t(s: i64) -> OffsetDateTime {
        OffsetDateTime::UNIX_EPOCH + Duration::seconds(s)
    }

    /// A run started at 0, the link heard throughout since 0 and just now.
    fn facts(now: i64) -> Facts<'static> {
        Facts {
            wanted: "running",
            held: false,
            actual: Some("running"),
            actual_since: Some(t(0)),
            actual_run: 1,
            wanted_run: 0,
            heard_at: None,
            link_heard_at: Some(t(now)),
            link_up_since: Some(t(0)),
        }
    }

    #[test]
    fn the_times_follow_from_one_setting() {
        let t = Times::default();
        assert_eq!(t.start_allowance(), Duration::seconds(120));
        assert_eq!(t.link_silent_after(), Duration::seconds(20));
        assert_eq!(t.silences_forgotten(), Duration::minutes(10));
        assert_eq!(t.sweep_every(), Duration::seconds(5));
    }

    #[test]
    fn a_new_run_has_two_minutes_to_be_heard() {
        assert_eq!(
            judge(Times::default(), &facts(120), t(120)),
            Verdict::Responding
        );
        assert_eq!(
            judge(Times::default(), &facts(121), t(121)),
            Verdict::NotResponding
        );
    }

    #[test]
    fn a_heard_runner_is_silent_after_60_s() {
        let f = Facts {
            heard_at: Some(t(500)),
            ..facts(560)
        };
        assert_eq!(judge(Times::default(), &f, t(560)), Verdict::Responding);
        let f = Facts {
            link_heard_at: Some(t(561)),
            ..f
        };
        assert_eq!(judge(Times::default(), &f, t(561)), Verdict::NotResponding);
    }

    #[test]
    fn nothing_is_judged_while_floor_services_is_silent_and_its_return_gives_a_fresh_allowance() {
        let f = Facts {
            heard_at: Some(t(500)),
            link_heard_at: Some(t(500)),
            ..facts(0)
        };
        assert_eq!(judge(Times::default(), &f, t(521)), Verdict::NotJudged);
        assert_eq!(judge(Times::default(), &f, t(5000)), Verdict::NotJudged);
        // heard again at 5000 after the gap: the runners have 60 s from then
        let back = Facts {
            link_heard_at: Some(t(5050)),
            link_up_since: Some(t(5000)),
            ..f.clone()
        };
        assert_eq!(judge(Times::default(), &back, t(5050)), Verdict::Responding);
        let back = Facts {
            link_heard_at: Some(t(5061)),
            ..back
        };
        assert_eq!(
            judge(Times::default(), &back, t(5061)),
            Verdict::NotResponding
        );
        assert_eq!(
            judge(
                Times::default(),
                &Facts {
                    link_heard_at: None,
                    ..f
                },
                t(521)
            ),
            Verdict::NotJudged
        );
    }

    #[test]
    fn only_a_runner_wanted_and_reported_running_and_not_held_is_judged() {
        let now = t(10_000);
        let base = facts(10_000);
        assert_eq!(judge(Times::default(), &base, now), Verdict::NotResponding);
        for f in [
            Facts {
                wanted: "idle",
                ..base.clone()
            },
            Facts {
                held: true,
                ..base.clone()
            },
            Facts {
                actual: Some("crashed"),
                ..base.clone()
            },
            Facts {
                actual: None,
                ..base.clone()
            },
            Facts {
                wanted_run: 2,
                ..base.clone()
            },
        ] {
            assert_eq!(
                judge(Times::default(), &f, now),
                Verdict::NotJudged,
                "{f:?}"
            );
        }
    }
}
