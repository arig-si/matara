//! Authorization as one pure function (SPEC §3.2, domain §8).
//!
//! `authorize(principal, action)` is `Allowed` iff the **holder rule** holds AND (the credential is a Session OR the
//! token carries the action's **scope**). Facts that decide a holder rule (a Work Item's Stations, a target's role)
//! travel inside the `Action`. Preconditions on state (`in_work`, `in_review`, …) are not policy: they are `409`s in
//! `app`. Reads of records the principal may not see are 404 and are filtered by `store::visibility`, not here.

use super::{
    grant::Purpose,
    ids::Uuid,
    principal::{Actor, Credential, Principal, Role, Scope},
    question::Party,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Allowed,
    Forbidden,
}

impl Verdict {
    pub fn is_allowed(self) -> bool {
        self == Verdict::Allowed
    }
}

/// What a read is about; the Station Worker rules of §8.2 differ per kind.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Read {
    /// A Floor Revision's structure (Floors, Revisions, Station Groups, Stations): a Station Worker reads its own.
    FloorStructure {
        floor_revision_id: Uuid,
    },
    /// Work Orders, Work Items, Rejections, Attachments, Spend Reports, History, streams. `visible_to_worker` is the
    /// §3.3 predicate evaluated for the record; Users and Service Accounts need no fact.
    Work {
        visible_to_worker: bool,
    },
    /// A Work Order by id, the root item alone (domain §8.2): a Station Worker reads it when it may read any Work Item
    /// of that Work Order. `reads_an_item` is that predicate; Users and Service Accounts need no fact.
    WorkOrder {
        reads_an_item: bool,
    },
    /// A Work Item's transcript: it holds all the agent read, so a Station Worker reads it only as the Worker of
    /// the item's customer Station (`customer_station`, `None` for an item ordered by a User); Users and Service
    /// Accounts who may read the Work Item do.
    Transcript {
        customer_station: Option<Uuid>,
    },
    StationPrompt {
        station_id: Uuid,
    },
    File {
        referenced: bool,
    },
    Skill {
        used_by_own_station: bool,
    },
    Outcomes,
    Users,
    /// The runs list of a Floor (ADR-0024): which Work Items of the Floor should have a runner. The infrastructure
    /// that runs or serves the Floor reads it with its own viewer account; a Station Worker, which sees only its
    /// Station's items, does not.
    Runs,
    /// Service Accounts' list and details, and other holders' API Tokens.
    ServiceAccounts,
}

/// One variant per domain action of SPEC §3.2.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Read(Read),
    ReadMe,
    ListOwnTokens,
    CreateOwnToken,
    RevokeOwnToken,
    CreateOutcome,
    ChangeOutcome,
    SubmitWorkOrder,
    ChangeWorkOrderFields,
    AcceptWorkOrder,
    RejectWorkOrder,
    /// `customer_station`: the Work Item's customer Station (none for a Work Order).
    ChangeBudget {
        customer_station: Option<Uuid>,
    },
    CreateChild {
        parent_supplier: Uuid,
    },
    Return {
        supplier: Uuid,
    },
    ReportSpend {
        supplier: Uuid,
    },
    MoveCursor {
        supplier: Uuid,
    },
    /// Report what actually happens to a Work Item (ADR-0022): by the Service Account that runs the item's Floor
    /// (`runs_floor`, the fact of its Floor grant, ADR-0024), or, for one release, by a Worker of the supplying
    /// Station.
    ReportActual {
        supplier: Uuid,
        runs_floor: bool,
    },
    /// Get a Station Worker token for a Station (ADR-0024): by the Service Account that serves the Station's Floor
    /// (`serves_floor`, the fact of its Floor grant).
    CreateStationWorkerToken {
        serves_floor: bool,
    },
    /// Report the session of a Work Item: what its runner is doing (ADR-0023).
    ReportSession {
        supplier: Uuid,
    },
    /// Say that a Floor's floor-services is alive (ADR-0026): the account that serves the Floor, as itself.
    FloorHeartbeat {
        serves_floor: bool,
    },
    /// Add a part to the transcript of a Work Item's session.
    KeepTranscript {
        supplier: Uuid,
    },
    CreateRepository {
        supplier: Uuid,
    },
    /// Accept a child Work Item.
    Accept {
        customer_station: Option<Uuid>,
    },
    /// Reject a child Work Item.
    Reject {
        customer_station: Option<Uuid>,
    },
    ChangeProfile {
        customer_station: Option<Uuid>,
    },
    /// Commit to a Work Item in handoff.
    Commit {
        supplier: Uuid,
    },
    /// Push back on a Work Item in handoff.
    PushBack {
        supplier: Uuid,
    },
    /// Amend a Work Item, which also replies to a push back.
    Amend {
        customer_station: Option<Uuid>,
    },
    /// Cancel a Work Item and what is open below it.
    Cancel {
        customer_station: Option<Uuid>,
    },
    /// Ask for a Work Item that a Station gave up on (or that crashed too often) to be started again (ADR-0023).
    Retry {
        customer_station: Option<Uuid>,
    },
    AskQuestion {
        supplier: Uuid,
        customer_station: Option<Uuid>,
    },
    AnswerQuestion {
        asked: Party,
    },
    BuildFloors,
    UploadFile {
        own_floor: bool,
    },
    CreateUser,
    /// `new_role` is the requested role change, if any.
    ChangeUser {
        target_role: Role,
        new_role: Option<Role>,
    },
    SetPassword,
    /// Set or reset the password, or change the email (the sign-in name), of a User of `target_role`: admin+ for
    /// Users below `admin`; only the Owner for admins and for the Owner (no one else, not even for oneself).
    ChangeCredentials {
        target_role: Role,
    },
    CreateServiceAccount,
    CreateServiceAccountToken,
    RevokeAnyToken,
    ReadServiceAccounts,
    /// Grant a Service Account a Floor, change the purpose or take the grant back (ADR-0024).
    ManageFloorGrants,
    /// T7, T8.
    Pause,
    Resume,
}

/// What a token needs to carry for an action.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Need {
    /// No token may do it, whatever its scopes (System-only actions).
    Nothing,
    /// Credential irrelevant (`ReadMe`).
    Free,
    One(Scope),
    AnyOf(&'static [Scope]),
    /// Revoking one's own token only removes power: any token will do.
    AnyToken,
}

fn user_like_role(actor: &Actor) -> Option<Role> {
    match actor {
        Actor::User { role, .. } | Actor::ServiceAccount { role, .. } => Some(*role),
        Actor::StationWorker { .. } | Actor::System => None,
    }
}

fn at_least(actor: &Actor, min: Role) -> bool {
    user_like_role(actor).is_some_and(|r| r >= min)
}

/// Whether the actor has at least the rights of an `admin` (a User or a Service Account without a Station).
pub fn is_admin(actor: &Actor) -> bool {
    at_least(actor, Role::Admin)
}

fn worker_station(actor: &Actor) -> Option<Uuid> {
    match actor {
        Actor::StationWorker { station_id, .. } => Some(*station_id),
        _ => None,
    }
}

/// The holder rule and the scope need of an action for an actor.
fn rule(actor: &Actor, action: &Action) -> (bool, Need) {
    let worker = worker_station(actor);
    let is_s = |id: &Uuid| worker == Some(*id);
    let is_s_opt = |id: &Option<Uuid>| id.as_ref().is_some_and(is_s);
    let member = at_least(actor, Role::Member);
    let admin = at_least(actor, Role::Admin);
    match action {
        Action::Read(r) => {
            let holder = match r {
                Read::FloorStructure { floor_revision_id } => match actor {
                    Actor::StationWorker {
                        floor_revision_id: own,
                        ..
                    } => own == floor_revision_id,
                    _ => at_least(actor, Role::Viewer),
                },
                Read::Work { visible_to_worker } => match actor {
                    Actor::StationWorker { .. } => *visible_to_worker,
                    _ => at_least(actor, Role::Viewer),
                },
                Read::WorkOrder { reads_an_item } => match actor {
                    Actor::StationWorker { .. } => *reads_an_item,
                    _ => at_least(actor, Role::Viewer),
                },
                Read::Transcript { customer_station } => match actor {
                    Actor::StationWorker { .. } => is_s_opt(customer_station),
                    _ => at_least(actor, Role::Viewer),
                },
                Read::StationPrompt { station_id } => match actor {
                    Actor::StationWorker { .. } => is_s(station_id),
                    _ => at_least(actor, Role::Viewer),
                },
                Read::File { referenced } => match actor {
                    Actor::StationWorker { .. } => *referenced,
                    _ => admin || (*referenced && at_least(actor, Role::Viewer)),
                },
                Read::Skill {
                    used_by_own_station,
                } => match actor {
                    Actor::StationWorker { .. } => *used_by_own_station,
                    _ => admin,
                },
                Read::Outcomes | Read::Users | Read::Runs => at_least(actor, Role::Viewer),
                Read::ServiceAccounts => admin,
            };
            (holder, Need::One(Scope::Read))
        }
        Action::ReadMe => (!matches!(actor, Actor::System), Need::Free),
        Action::ListOwnTokens => (matches!(actor, Actor::User { .. }), Need::One(Scope::Read)),
        // the "admin scope or a Session" rule of CreateOwnToken is in `authorize`
        Action::CreateOwnToken => (matches!(actor, Actor::User { .. }), Need::One(Scope::Admin)),
        Action::RevokeOwnToken => (matches!(actor, Actor::User { .. }), Need::AnyToken),
        Action::CreateOutcome | Action::ChangeOutcome => (member, Need::One(Scope::OutcomesWrite)),
        Action::SubmitWorkOrder
        | Action::ChangeWorkOrderFields
        | Action::AcceptWorkOrder
        | Action::RejectWorkOrder => (member, Need::One(Scope::Work)),
        Action::ChangeBudget { customer_station } => {
            (member || is_s_opt(customer_station), Need::One(Scope::Work))
        }
        Action::CreateChild { parent_supplier: s }
        | Action::Return { supplier: s }
        | Action::ReportSpend { supplier: s }
        | Action::MoveCursor { supplier: s }
        | Action::ReportSession { supplier: s }
        | Action::KeepTranscript { supplier: s }
        | Action::CreateRepository { supplier: s }
        | Action::Commit { supplier: s }
        | Action::PushBack { supplier: s } => (is_s(s), Need::One(Scope::Work)),
        // the infrastructure that runs the Floor, as itself; the supplying Station's Worker until the cleanup step
        Action::ReportActual {
            supplier,
            runs_floor,
        } => match actor {
            Actor::StationWorker { .. } => (is_s(supplier), Need::One(Scope::Work)),
            Actor::ServiceAccount { .. } => (*runs_floor, Need::One(Scope::RunsReport)),
            _ => (false, Need::One(Scope::Work)),
        },
        Action::CreateStationWorkerToken { serves_floor }
        | Action::FloorHeartbeat { serves_floor } => (
            matches!(actor, Actor::ServiceAccount { .. }) && *serves_floor,
            Need::One(Scope::StationsServe),
        ),
        Action::Accept { customer_station } | Action::Reject { customer_station } => {
            (is_s_opt(customer_station), Need::One(Scope::Work))
        }
        // the customer, as for `Cancel`; an Owner may also ask for a retry of any item
        Action::Retry { customer_station } => (
            match customer_station {
                None => member,
                Some(s) => is_s(s) || user_like_role(actor) == Some(Role::Owner),
            },
            Need::One(Scope::Work),
        ),
        Action::ChangeProfile { customer_station }
        | Action::Amend { customer_station }
        | Action::Cancel { customer_station } => (
            match customer_station {
                None => member,
                Some(s) => is_s(s),
            },
            Need::One(Scope::Work),
        ),
        Action::AskQuestion {
            supplier,
            customer_station,
        } => (
            is_s(supplier) || is_s_opt(customer_station),
            Need::One(Scope::Work),
        ),
        Action::AnswerQuestion { asked } => (asked.is(actor), Need::One(Scope::Work)),
        Action::BuildFloors => (admin, Need::One(Scope::FloorsWrite)),
        Action::UploadFile { own_floor } => match actor {
            Actor::StationWorker { .. } => (*own_floor, Need::One(Scope::Work)),
            _ => (member, Need::AnyOf(&[Scope::Work, Scope::FloorsWrite])),
        },
        Action::CreateUser | Action::SetPassword => (admin, Need::One(Scope::Admin)),
        Action::ChangeCredentials { target_role } => {
            let holder = if *target_role >= Role::Admin {
                user_like_role(actor) == Some(Role::Owner)
            } else {
                admin
            };
            (holder, Need::One(Scope::Admin))
        }
        Action::ChangeUser {
            target_role,
            new_role,
        } => {
            // §5.2: the role of an admin, or any role change to/from owner, is the Owner's
            let owner_only = new_role.is_some_and(|n| n == Role::Owner)
                || (new_role.is_some() && matches!(target_role, Role::Admin | Role::Owner));
            let holder = if owner_only {
                user_like_role(actor) == Some(Role::Owner)
            } else {
                admin
            };
            (holder, Need::One(Scope::Admin))
        }
        Action::CreateServiceAccount
        | Action::CreateServiceAccountToken
        | Action::RevokeAnyToken
        | Action::ManageFloorGrants => (admin, Need::One(Scope::Admin)),
        // "`read` suffices for reading Service Accounts as admin"
        Action::ReadServiceAccounts => (admin, Need::AnyOf(&[Scope::Admin, Scope::Read])),
        Action::Pause | Action::Resume => (false, Need::Nothing),
    }
}

/// Decide an action for a principal (SPEC §3.2). The System Actor may do exactly T7 and T8.
pub fn authorize(principal: &Principal, action: &Action) -> Verdict {
    if matches!(principal.actor, Actor::System) {
        return if matches!(action, Action::Pause | Action::Resume) {
            Verdict::Allowed
        } else {
            Verdict::Forbidden
        };
    }
    let (holder, need) = rule(&principal.actor, action);
    if !holder {
        return Verdict::Forbidden;
    }
    let scoped = match (&principal.credential, need) {
        (_, Need::Nothing) => false,
        (_, Need::Free) => true,
        // a Session carries all of its User's rights; sessions are never Station Workers' or Service Accounts'
        (Credential::Session { .. }, _) => matches!(principal.actor, Actor::User { .. }),
        (Credential::Token { scopes, .. }, Need::One(s)) => scopes.contains(&s),
        (Credential::Token { scopes, .. }, Need::AnyOf(any)) => {
            any.iter().any(|s| scopes.contains(s))
        }
        (Credential::Token { .. }, Need::AnyToken) => true,
    };
    if scoped {
        Verdict::Allowed
    } else {
        Verdict::Forbidden
    }
}

/// The most a holder's tokens may be scoped to (§8.4: "A token's Scopes MUST NOT exceed what its holder may do").
/// viewer: `read`; member: + `work`, `outcomes:write`; admin and owner: all five. A Station Worker: `read`, `work`.
/// A Service Account without a Station follows its role (never `owner`); the System Actor has none.
pub fn scope_ceiling(actor: &Actor) -> Vec<Scope> {
    match actor {
        Actor::StationWorker { .. } => vec![Scope::Read, Scope::Work],
        Actor::System => Vec::new(),
        Actor::User { role, .. } | Actor::ServiceAccount { role, .. } => match role {
            Role::Viewer => vec![Scope::Read],
            Role::Member => vec![Scope::Read, Scope::Work, Scope::OutcomesWrite],
            Role::Admin | Role::Owner => vec![
                Scope::Read,
                Scope::Work,
                Scope::OutcomesWrite,
                Scope::FloorsWrite,
                Scope::Admin,
            ],
        },
    }
}

/// The ceiling of a holder that has Floor grants of `purposes` (ADR-0024): a Service Account with a role may also
/// carry the scope of each purpose it is granted some Floor for. Users, Station Workers and the System never carry
/// those scopes, whatever is passed.
pub fn scope_ceiling_with_grants(actor: &Actor, purposes: &[Purpose]) -> Vec<Scope> {
    let mut ceiling = scope_ceiling(actor);
    if matches!(actor, Actor::ServiceAccount { .. }) {
        ceiling.extend(purposes.iter().map(|p| p.scope()));
        ceiling.sort();
        ceiling.dedup();
    }
    ceiling
}

/// The requested scopes that exceed `holder`'s ceiling and, when the new token is made by a token, that token's
/// own scopes (`scope_exceeds_holder`). Empty means the request is within bounds. Sorted and unique.
pub fn scopes_over_ceiling(
    holder: &Actor,
    creating: Option<&Credential>,
    requested: &[Scope],
) -> Vec<Scope> {
    scopes_over_ceiling_with_grants(holder, &[], creating, requested)
}

/// `scopes_over_ceiling` for a holder with Floor grants of `purposes`. A granted scope (`Scope::GRANTED`) is not
/// held to the creating token's scopes: no User's token carries one, and the creator already holds `admin`, which
/// is what grants a Floor in the first place.
pub fn scopes_over_ceiling_with_grants(
    holder: &Actor,
    purposes: &[Purpose],
    creating: Option<&Credential>,
    requested: &[Scope],
) -> Vec<Scope> {
    let ceiling = scope_ceiling_with_grants(holder, purposes);
    let mut over: Vec<Scope> = requested
        .iter()
        .copied()
        .filter(|s| {
            !ceiling.contains(s)
                || (!Scope::GRANTED.contains(s)
                    && matches!(creating, Some(Credential::Token { scopes, .. }) if !scopes.contains(s)))
        })
        .collect();
    over.sort();
    over.dedup();
    over
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::ids::new_id;

    const ALL: [Scope; 5] = [
        Scope::Read,
        Scope::Work,
        Scope::OutcomesWrite,
        Scope::FloorsWrite,
        Scope::Admin,
    ];

    fn user(role: Role) -> Actor {
        Actor::User { id: new_id(), role }
    }
    fn sa(role: Role) -> Actor {
        Actor::ServiceAccount { id: new_id(), role }
    }
    fn worker(station: Uuid) -> Actor {
        Actor::StationWorker {
            service_account_id: new_id(),
            station_id: station,
            floor_revision_id: new_id(),
        }
    }
    fn tok(actor: Actor, scopes: &[Scope]) -> Principal {
        Principal {
            actor,
            credential: Credential::Token {
                id: new_id(),
                scopes: scopes.to_vec(),
            },
        }
    }
    fn session(actor: Actor) -> Principal {
        Principal {
            actor,
            credential: Credential::Session { id: new_id() },
        }
    }
    fn ok(p: &Principal, a: Action) -> bool {
        authorize(p, &a).is_allowed()
    }

    /// The row's holder rule, scope presence and credential: for every user-like role the lowest role that may do
    /// it, with and without the scope, and with a Session; Station Workers separately.
    fn user_row(action: Action, min: Option<Role>, scope: Scope) {
        for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
            let allowed_role = min.is_some_and(|m| role >= m);
            for actor in [user(role), sa(role)] {
                if matches!(
                    actor,
                    Actor::ServiceAccount {
                        role: Role::Owner,
                        ..
                    }
                ) {
                    continue; // never exists
                }
                assert_eq!(
                    ok(&tok(actor.clone(), &[scope]), action),
                    allowed_role,
                    "{action:?} {actor:?} with {scope:?}"
                );
                let others: Vec<Scope> = ALL.into_iter().filter(|s| *s != scope).collect();
                assert!(
                    !ok(&tok(actor.clone(), &others), action),
                    "{action:?} {actor:?} without {scope:?}"
                );
                assert!(!ok(&tok(actor.clone(), &[]), action));
            }
            assert_eq!(
                ok(&session(user(role)), action),
                allowed_role,
                "{action:?} {role:?} with a Session"
            );
        }
    }

    // ---- §3.2 row: Read(*)
    #[test]
    fn read_rows_for_users_and_service_accounts() {
        let rev = new_id();
        for a in [
            Action::Read(Read::FloorStructure {
                floor_revision_id: rev,
            }),
            Action::Read(Read::Work {
                visible_to_worker: false,
            }),
            Action::Read(Read::WorkOrder {
                reads_an_item: false,
            }),
            Action::Read(Read::Transcript {
                customer_station: None,
            }),
            Action::Read(Read::Outcomes),
            Action::Read(Read::Users),
        ] {
            user_row(a, Some(Role::Viewer), Scope::Read);
        }
        user_row(
            Action::Read(Read::ServiceAccounts),
            Some(Role::Admin),
            Scope::Read,
        );
    }

    #[test]
    fn read_rows_for_station_workers() {
        let s = new_id();
        let own_rev = new_id();
        let w = Actor::StationWorker {
            service_account_id: new_id(),
            station_id: s,
            floor_revision_id: own_rev,
        };
        let t = tok(w.clone(), &[Scope::Read, Scope::Work]);
        assert!(ok(
            &t,
            Action::Read(Read::FloorStructure {
                floor_revision_id: own_rev
            })
        ));
        assert!(!ok(
            &t,
            Action::Read(Read::FloorStructure {
                floor_revision_id: new_id()
            })
        ));
        assert!(ok(
            &t,
            Action::Read(Read::Work {
                visible_to_worker: true
            })
        ));
        assert!(!ok(
            &t,
            Action::Read(Read::Work {
                visible_to_worker: false
            })
        ));
        assert!(ok(
            &t,
            Action::Read(Read::WorkOrder {
                reads_an_item: true
            })
        ));
        assert!(!ok(
            &t,
            Action::Read(Read::WorkOrder {
                reads_an_item: false
            })
        ));
        for r in [
            Read::Outcomes,
            Read::Users,
            Read::ServiceAccounts,
            Read::Transcript {
                customer_station: None,
            },
            Read::Transcript {
                customer_station: Some(new_id()),
            },
        ] {
            assert!(!ok(&t, Action::Read(r)), "{r:?}");
        }
        let no_read = tok(w, &[Scope::Work]);
        assert!(!ok(
            &no_read,
            Action::Read(Read::Work {
                visible_to_worker: true
            })
        ));
        assert!(!ok(
            &no_read,
            Action::Read(Read::WorkOrder {
                reads_an_item: true
            })
        ));
    }

    // ---- ReadMe
    #[test]
    fn read_me_is_for_everyone_authenticated_without_scope() {
        let s = new_id();
        for actor in [
            user(Role::Viewer),
            user(Role::Owner),
            sa(Role::Viewer),
            worker(s),
        ] {
            assert!(ok(&tok(actor.clone(), &[]), Action::ReadMe), "{actor:?}");
            if matches!(actor, Actor::User { .. }) {
                assert!(ok(&session(actor.clone()), Action::ReadMe));
            }
        }
    }

    // ---- personal tokens
    #[test]
    fn own_token_rows() {
        let s = new_id();
        for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
            let u = user(role);
            assert!(ok(&tok(u.clone(), &[Scope::Read]), Action::ListOwnTokens));
            assert!(!ok(&tok(u.clone(), &[Scope::Work]), Action::ListOwnTokens));
            assert!(ok(&session(u.clone()), Action::ListOwnTokens));
            // create: the admin scope, or a Session
            assert!(ok(&tok(u.clone(), &[Scope::Admin]), Action::CreateOwnToken));
            assert!(!ok(
                &tok(u.clone(), &[Scope::Read, Scope::Work]),
                Action::CreateOwnToken
            ));
            assert!(ok(&session(u.clone()), Action::CreateOwnToken));
            // revoke own: any scope, even none beyond the token itself
            assert!(ok(&tok(u.clone(), &[Scope::Read]), Action::RevokeOwnToken));
            assert!(ok(
                &tok(u.clone(), &[Scope::OutcomesWrite]),
                Action::RevokeOwnToken
            ));
            assert!(ok(&session(u), Action::RevokeOwnToken));
        }
        // a Service Account has no personal tokens; neither has a Station Worker
        for actor in [sa(Role::Admin), sa(Role::Member), worker(s)] {
            for a in [
                Action::ListOwnTokens,
                Action::CreateOwnToken,
                Action::RevokeOwnToken,
            ] {
                assert!(!ok(&tok(actor.clone(), &ALL), a), "{a:?} {actor:?}");
            }
        }
    }

    // ---- outcomes, work orders
    #[test]
    fn outcome_rows() {
        for a in [Action::CreateOutcome, Action::ChangeOutcome] {
            user_row(a, Some(Role::Member), Scope::OutcomesWrite);
            assert!(!ok(&tok(worker(new_id()), &ALL), a));
        }
    }

    #[test]
    fn work_order_rows() {
        for a in [
            Action::SubmitWorkOrder,
            Action::ChangeWorkOrderFields,
            Action::AcceptWorkOrder,
            Action::RejectWorkOrder,
        ] {
            user_row(a, Some(Role::Member), Scope::Work);
            assert!(
                !ok(&tok(worker(new_id()), &ALL), a),
                "Station Workers must not {a:?}"
            );
        }
    }

    #[test]
    fn change_budget_row() {
        let s = new_id();
        let item = Action::ChangeBudget {
            customer_station: Some(s),
        };
        user_row(item, Some(Role::Member), Scope::Work);
        // a Station Worker: only as the customer Station, with `work`
        let w = worker(s);
        assert!(ok(&tok(w.clone(), &[Scope::Work]), item));
        assert!(!ok(&tok(w.clone(), &[Scope::Read]), item));
        assert!(!ok(&tok(worker(new_id()), &ALL), item));
        // a Work Order has no customer Station
        assert!(!ok(
            &tok(w, &ALL),
            Action::ChangeBudget {
                customer_station: None
            }
        ));
        assert!(ok(
            &tok(user(Role::Member), &[Scope::Work]),
            Action::ChangeBudget {
                customer_station: None
            }
        ));
    }

    // ---- Station work (§8.1 last line, §8.2)
    #[test]
    fn station_actions_are_for_the_station_only() {
        let s = new_id();
        let other = new_id();
        let actions = |station: Uuid| {
            [
                Action::CreateChild {
                    parent_supplier: station,
                },
                Action::Return { supplier: station },
                Action::ReportSpend { supplier: station },
                Action::MoveCursor { supplier: station },
                Action::ReportActual {
                    supplier: station,
                    runs_floor: false,
                },
                Action::ReportSession { supplier: station },
                Action::KeepTranscript { supplier: station },
                Action::CreateRepository { supplier: station },
                Action::Commit { supplier: station },
                Action::PushBack { supplier: station },
                Action::Accept {
                    customer_station: Some(station),
                },
                Action::Reject {
                    customer_station: Some(station),
                },
            ]
        };
        for a in actions(s) {
            assert!(ok(&tok(worker(s), &[Scope::Work]), a), "{a:?}");
            assert!(!ok(&tok(worker(s), &[Scope::Read]), a), "{a:?} needs work");
            assert!(!ok(&tok(worker(other), &ALL), a), "{a:?} other Station");
            // Users must not do Stations' work, whatever their role or scope
            for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
                assert!(!ok(&tok(user(role), &ALL), a), "{a:?} {role:?}");
                assert!(!ok(&session(user(role)), a), "{a:?} {role:?} Session");
            }
            for role in [Role::Viewer, Role::Member, Role::Admin] {
                assert!(!ok(&tok(sa(role), &ALL), a), "{a:?} SA {role:?}");
            }
        }
        // accepting a Work Order's root has no customer Station
        assert!(!ok(
            &tok(worker(s), &ALL),
            Action::Accept {
                customer_station: None
            }
        ));
    }

    // ---- admin rows
    #[test]
    fn build_floors_row() {
        user_row(Action::BuildFloors, Some(Role::Admin), Scope::FloorsWrite);
        assert!(!ok(&tok(worker(new_id()), &ALL), Action::BuildFloors));
    }

    #[test]
    fn user_management_rows() {
        for a in [Action::CreateUser, Action::SetPassword] {
            user_row(a, Some(Role::Admin), Scope::Admin);
            assert!(!ok(&tok(worker(new_id()), &ALL), a));
        }
    }

    #[test]
    fn credentials_of_admins_and_the_owner_are_the_owners_to_change() {
        for target in [Role::Viewer, Role::Member] {
            user_row(
                Action::ChangeCredentials {
                    target_role: target,
                },
                Some(Role::Admin),
                Scope::Admin,
            );
        }
        for target in [Role::Admin, Role::Owner] {
            let a = Action::ChangeCredentials {
                target_role: target,
            };
            user_row(a, Some(Role::Owner), Scope::Admin);
            assert!(!ok(&tok(user(Role::Admin), &ALL), a), "{target:?}");
            assert!(!ok(&tok(sa(Role::Admin), &ALL), a));
            assert!(!ok(&tok(worker(new_id()), &ALL), a));
        }
    }

    #[test]
    fn change_user_row() {
        let plain = Action::ChangeUser {
            target_role: Role::Member,
            new_role: Some(Role::Admin),
        };
        user_row(plain, Some(Role::Admin), Scope::Admin);
        user_row(
            Action::ChangeUser {
                target_role: Role::Member,
                new_role: None,
            },
            Some(Role::Admin),
            Scope::Admin,
        );
        // name/email of an admin: admin+; its role: owner only
        user_row(
            Action::ChangeUser {
                target_role: Role::Admin,
                new_role: None,
            },
            Some(Role::Admin),
            Scope::Admin,
        );
        user_row(
            Action::ChangeUser {
                target_role: Role::Admin,
                new_role: Some(Role::Member),
            },
            Some(Role::Owner),
            Scope::Admin,
        );
        // to or from owner: owner only
        user_row(
            Action::ChangeUser {
                target_role: Role::Member,
                new_role: Some(Role::Owner),
            },
            Some(Role::Owner),
            Scope::Admin,
        );
        user_row(
            Action::ChangeUser {
                target_role: Role::Owner,
                new_role: Some(Role::Admin),
            },
            Some(Role::Owner),
            Scope::Admin,
        );
        assert!(!ok(&tok(worker(new_id()), &ALL), plain));
    }

    #[test]
    fn service_account_rows() {
        for a in [
            Action::CreateServiceAccount,
            Action::CreateServiceAccountToken,
            Action::RevokeAnyToken,
        ] {
            user_row(a, Some(Role::Admin), Scope::Admin);
            assert!(!ok(&tok(worker(new_id()), &ALL), a));
        }
    }

    #[test]
    fn read_service_accounts_row_accepts_admin_or_read() {
        // `read` suffices for reading Service Accounts as admin, and so does `admin`
        let a = Action::ReadServiceAccounts;
        for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
            let allowed = role >= Role::Admin;
            assert_eq!(ok(&tok(user(role), &[Scope::Read]), a), allowed);
            assert_eq!(ok(&tok(user(role), &[Scope::Admin]), a), allowed);
            assert!(!ok(&tok(user(role), &[Scope::Work, Scope::FloorsWrite]), a));
            assert_eq!(ok(&session(user(role)), a), allowed);
        }
        assert!(ok(&tok(sa(Role::Admin), &[Scope::Read]), a));
        assert!(!ok(&tok(sa(Role::Member), &ALL), a));
        assert!(!ok(&tok(worker(new_id()), &ALL), a));
    }

    // ---- System only
    #[test]
    fn pause_resume_are_for_the_system_only() {
        let system = Principal {
            actor: Actor::System,
            credential: Credential::Session { id: new_id() },
        };
        for a in [Action::Pause, Action::Resume] {
            assert!(ok(&system, a));
            for actor in [user(Role::Owner), sa(Role::Admin), worker(new_id())] {
                assert!(!ok(&tok(actor.clone(), &ALL), a), "{a:?} {actor:?}");
                assert!(!ok(&session(actor), a));
            }
        }
        // and the System does nothing else
        for a in [
            Action::ReadMe,
            Action::BuildFloors,
            Action::SubmitWorkOrder,
            Action::Read(Read::Outcomes),
        ] {
            assert!(!ok(&system, a), "{a:?}");
        }
    }

    // ---- §8.4 scope ceilings
    #[test]
    fn ceilings_per_holder() {
        use Scope::*;
        assert_eq!(scope_ceiling(&user(Role::Viewer)), [Read]);
        assert_eq!(
            scope_ceiling(&user(Role::Member)),
            [Read, Work, OutcomesWrite]
        );
        assert_eq!(scope_ceiling(&user(Role::Admin)), ALL);
        assert_eq!(scope_ceiling(&user(Role::Owner)), ALL);
        assert_eq!(scope_ceiling(&worker(new_id())), [Read, Work]);
        assert_eq!(scope_ceiling(&sa(Role::Viewer)), [Read]);
        assert_eq!(
            scope_ceiling(&sa(Role::Member)),
            [Read, Work, OutcomesWrite]
        );
        assert_eq!(
            scope_ceiling(&sa(Role::Admin)),
            ALL,
            "a role-admin Service Account may hold `admin`"
        );
        assert!(scope_ceiling(&Actor::System).is_empty());
    }

    #[test]
    fn requested_scopes_over_the_ceiling_are_named() {
        use Scope::*;
        let viewer = user(Role::Viewer);
        assert!(scopes_over_ceiling(&viewer, None, &[Read]).is_empty());
        assert_eq!(
            scopes_over_ceiling(&viewer, None, &[Admin, Work, Read, Work]),
            [Work, Admin]
        );
        let w = worker(new_id());
        assert_eq!(
            scopes_over_ceiling(&w, None, &[Read, Work, FloorsWrite]),
            [FloorsWrite]
        );
        // created through a token: also within that token's scopes
        let narrow = Credential::Token {
            id: new_id(),
            scopes: vec![Read, Admin],
        };
        assert_eq!(
            scopes_over_ceiling(&user(Role::Admin), Some(&narrow), &[Read, Work, Admin]),
            [Work]
        );
        // a Session adds no limit of its own
        let s = Credential::Session { id: new_id() };
        assert!(scopes_over_ceiling(&user(Role::Admin), Some(&s), &ALL).is_empty());
        // a Service Account token made by an admin: within the Service Account's role
        assert_eq!(
            scopes_over_ceiling(&sa(Role::Member), Some(&narrow), &[Read]),
            Vec::<Scope>::new()
        );
        assert_eq!(
            scopes_over_ceiling(&sa(Role::Member), None, &[FloorsWrite, Admin]),
            [FloorsWrite, Admin]
        );
    }

    #[test]
    fn station_1_11_a_station_worker_reads_the_prompt_of_its_own_station_only() {
        let s = new_id();
        let own = |station| {
            Action::Read(Read::StationPrompt {
                station_id: station,
            })
        };
        assert!(ok(&tok(worker(s), &[Scope::Read]), own(s)));
        assert!(!ok(&tok(worker(s), &[Scope::Read]), own(new_id())));
        assert!(!ok(&tok(worker(s), &[Scope::Work]), own(s)));
        user_row(own(s), Some(Role::Viewer), Scope::Read);
    }

    #[test]
    fn profile_the_customer_changes_an_items_profile() {
        let s = new_id();
        let child = Action::ChangeProfile {
            customer_station: Some(s),
        };
        assert!(ok(&tok(worker(s), &[Scope::Work]), child));
        assert!(!ok(&tok(worker(s), &[Scope::Read]), child));
        assert!(!ok(&tok(worker(new_id()), &ALL), child));
        for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
            assert!(!ok(&tok(user(role), &ALL), child), "{role:?}");
        }
        let order = Action::ChangeProfile {
            customer_station: None,
        };
        user_row(order, Some(Role::Member), Scope::Work);
        assert!(!ok(&tok(worker(s), &ALL), order));
    }

    #[test]
    fn the_customer_amends() {
        let s = new_id();
        let child = Action::Amend {
            customer_station: Some(s),
        };
        assert!(ok(&tok(worker(s), &[Scope::Work]), child));
        assert!(!ok(&tok(worker(s), &[Scope::Read]), child));
        assert!(!ok(&tok(worker(new_id()), &ALL), child));
        for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
            assert!(!ok(&tok(user(role), &ALL), child), "{role:?}");
        }
        let order = Action::Amend {
            customer_station: None,
        };
        user_row(order, Some(Role::Member), Scope::Work);
        assert!(!ok(&tok(worker(s), &ALL), order));
    }

    #[test]
    fn the_customer_cancels() {
        let s = new_id();
        let child = Action::Cancel {
            customer_station: Some(s),
        };
        assert!(ok(&tok(worker(s), &[Scope::Work]), child));
        assert!(!ok(&tok(worker(s), &[Scope::Read]), child));
        assert!(!ok(&tok(worker(new_id()), &ALL), child));
        for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
            assert!(!ok(&tok(user(role), &ALL), child), "{role:?}");
            assert!(!ok(&session(user(role)), child), "{role:?} Session");
        }
        let order = Action::Cancel {
            customer_station: None,
        };
        user_row(order, Some(Role::Member), Scope::Work);
        assert!(!ok(&tok(worker(s), &ALL), order));
    }

    #[test]
    fn retry_is_for_the_customer_and_owners() {
        let s = new_id();
        let child = Action::Retry {
            customer_station: Some(s),
        };
        assert!(ok(&tok(worker(s), &[Scope::Work]), child));
        assert!(!ok(&tok(worker(s), &[Scope::Read]), child));
        assert!(!ok(&tok(worker(new_id()), &ALL), child), "other Station");
        assert!(ok(&tok(user(Role::Owner), &ALL), child), "Owner");
        for role in [Role::Viewer, Role::Member, Role::Admin] {
            assert!(!ok(&tok(user(role), &ALL), child), "{role:?}");
        }
        let order = Action::Retry {
            customer_station: None,
        };
        assert!(!ok(&tok(worker(s), &ALL), order));
        assert!(!ok(&tok(user(Role::Viewer), &ALL), order));
        for role in [Role::Member, Role::Admin, Role::Owner] {
            assert!(ok(&tok(user(role), &ALL), order), "{role:?}");
            assert!(
                !ok(&tok(user(role), &[Scope::Read]), order),
                "{role:?} scope"
            );
        }
    }

    #[test]
    fn questions_8_the_supplier_or_customer_station_asks_and_no_user_does() {
        let (sup, req) = (new_id(), new_id());
        let a = Action::AskQuestion {
            supplier: sup,
            customer_station: Some(req),
        };
        assert!(ok(&tok(worker(sup), &[Scope::Work]), a));
        assert!(ok(&tok(worker(req), &[Scope::Work]), a));
        assert!(!ok(&tok(worker(sup), &[Scope::Read]), a));
        assert!(!ok(&tok(worker(new_id()), &ALL), a));
        for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
            assert!(!ok(&tok(user(role), &ALL), a), "{role:?}");
            assert!(!ok(&session(user(role)), a), "{role:?} Session");
        }
        for role in [Role::Viewer, Role::Member, Role::Admin] {
            assert!(!ok(&tok(sa(role), &ALL), a), "SA {role:?}");
        }
        let on_order = Action::AskQuestion {
            supplier: sup,
            customer_station: None,
        };
        assert!(ok(&tok(worker(sup), &[Scope::Work]), on_order));
        assert!(!ok(&tok(worker(req), &ALL), on_order));
    }

    #[test]
    fn questions_8_only_the_actor_asked_answers() {
        let s = new_id();
        let at_station = Action::AnswerQuestion {
            asked: Party::Station(s),
        };
        assert!(ok(&tok(worker(s), &[Scope::Work]), at_station));
        assert!(!ok(&tok(worker(s), &[Scope::Read]), at_station));
        assert!(!ok(&tok(worker(new_id()), &ALL), at_station));
        assert!(!ok(&tok(user(Role::Owner), &ALL), at_station));
        let u = new_id();
        let to_user = Action::AnswerQuestion {
            asked: Party::User(u),
        };
        let asked = Actor::User {
            id: u,
            role: Role::Viewer,
        };
        assert!(ok(&tok(asked.clone(), &[Scope::Work]), to_user));
        assert!(ok(&session(asked.clone()), to_user));
        assert!(!ok(&tok(asked, &[Scope::Read]), to_user));
        assert!(!ok(&tok(user(Role::Owner), &ALL), to_user));
        assert!(!ok(&session(user(Role::Owner)), to_user));
        let a = new_id();
        let to_sa = Action::AnswerQuestion {
            asked: Party::ServiceAccount(a),
        };
        let sa_asked = Actor::ServiceAccount {
            id: a,
            role: Role::Member,
        };
        assert!(ok(&tok(sa_asked, &[Scope::Work]), to_sa));
        assert!(!ok(&tok(sa(Role::Admin), &ALL), to_sa));
        let system = Principal {
            actor: Actor::System,
            credential: Credential::Session { id: new_id() },
        };
        for act in [at_station, to_user, to_sa] {
            assert!(!ok(&system, act));
        }
    }

    #[test]
    fn files_are_read_by_admins_and_by_readers_of_a_reference() {
        for referenced in [false, true] {
            let a = Action::Read(Read::File { referenced });
            user_row(
                a,
                Some(if referenced {
                    Role::Viewer
                } else {
                    Role::Admin
                }),
                Scope::Read,
            );
            let w = tok(worker(new_id()), &[Scope::Read, Scope::Work]);
            assert_eq!(ok(&w, a), referenced);
            assert!(!ok(&tok(worker(new_id()), &[Scope::Work]), a));
        }
    }

    #[test]
    fn skills_are_read_by_admins_and_by_the_worker_of_a_station_using_them() {
        for used in [false, true] {
            let a = Action::Read(Read::Skill {
                used_by_own_station: used,
            });
            user_row(a, Some(Role::Admin), Scope::Read);
            let w = tok(worker(new_id()), &[Scope::Read, Scope::Work]);
            assert_eq!(ok(&w, a), used);
        }
    }

    #[test]
    fn files_are_uploaded_by_members_and_the_workers_of_the_floor() {
        for own_floor in [false, true] {
            let a = Action::UploadFile { own_floor };
            for scope in [Scope::Work, Scope::FloorsWrite] {
                for role in [Role::Viewer, Role::Member, Role::Admin] {
                    assert_eq!(ok(&tok(user(role), &[scope]), a), role >= Role::Member);
                    assert_eq!(ok(&tok(sa(role), &[scope]), a), role >= Role::Member);
                }
            }
            assert!(!ok(&tok(user(Role::Owner), &[Scope::Read]), a));
            assert!(ok(&session(user(Role::Member)), a));
            let w = worker(new_id());
            assert_eq!(
                ok(&tok(w.clone(), &[Scope::Read, Scope::Work]), a),
                own_floor
            );
            assert!(!ok(&tok(w, &[Scope::Read]), a));
        }
    }

    // ---- Floor grants (ADR-0024)
    #[test]
    fn floor_grants_are_managed_by_admins_only() {
        user_row(Action::ManageFloorGrants, Some(Role::Admin), Scope::Admin);
        assert!(!ok(&tok(worker(new_id()), &ALL), Action::ManageFloorGrants));
        let granted = [Scope::RunsReport, Scope::StationsServe];
        for role in [Role::Viewer, Role::Member] {
            assert!(!ok(&tok(sa(role), &granted), Action::ManageFloorGrants));
        }
    }

    #[test]
    fn actual_is_reported_by_the_account_that_runs_the_floor_or_the_supplying_worker() {
        let s = new_id();
        let mine = Action::ReportActual {
            supplier: s,
            runs_floor: true,
        };
        let not_mine = Action::ReportActual {
            supplier: s,
            runs_floor: false,
        };
        for role in [Role::Viewer, Role::Member, Role::Admin] {
            let runner = sa(role);
            assert!(
                ok(&tok(runner.clone(), &[Scope::RunsReport]), mine),
                "{role:?}"
            );
            // its token needs runs:report; `work` or every role scope is not it
            assert!(!ok(&tok(runner.clone(), &ALL), mine), "{role:?}");
            assert!(
                !ok(&tok(runner.clone(), &[Scope::StationsServe]), mine),
                "a serves token"
            );
            // no grant of the item's Floor (another Floor's, or a serves grant): no report
            assert!(!ok(
                &tok(runner, &[Scope::RunsReport, Scope::StationsServe]),
                not_mine
            ));
        }
        // a User never reports actual, whatever it holds
        for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
            for a in [mine, not_mine] {
                assert!(!ok(&tok(user(role), &ALL), a), "{role:?}");
                assert!(!ok(&session(user(role)), a), "{role:?} Session");
            }
        }
        // the supplying Station's Worker still does, for one release, with `work`; a grant fact does not widen it
        assert!(ok(&tok(worker(s), &[Scope::Work]), not_mine));
        assert!(ok(&tok(worker(s), &[Scope::Work]), mine));
        assert!(!ok(&tok(worker(s), &[Scope::RunsReport]), mine));
        assert!(!ok(&tok(worker(new_id()), &ALL), mine), "another Station");
    }

    #[test]
    fn station_worker_tokens_are_for_the_account_that_serves_the_floor() {
        let mine = Action::CreateStationWorkerToken { serves_floor: true };
        let not_mine = Action::CreateStationWorkerToken {
            serves_floor: false,
        };
        for role in [Role::Viewer, Role::Member, Role::Admin] {
            let server = sa(role);
            assert!(ok(&tok(server.clone(), &[Scope::StationsServe]), mine));
            assert!(!ok(&tok(server.clone(), &ALL), mine), "{role:?}");
            assert!(
                !ok(&tok(server.clone(), &[Scope::RunsReport]), mine),
                "a runs token"
            );
            assert!(!ok(
                &tok(server, &[Scope::RunsReport, Scope::StationsServe]),
                not_mine
            ));
        }
        for role in [Role::Viewer, Role::Member, Role::Admin, Role::Owner] {
            assert!(!ok(&tok(user(role), &ALL), mine), "{role:?}");
            assert!(!ok(&session(user(role)), mine), "{role:?} Session");
        }
        assert!(!ok(&tok(worker(new_id()), &ALL), mine));
    }

    #[test]
    fn the_runs_list_is_read_by_viewers_and_up_and_by_no_station_worker() {
        user_row(Action::Read(Read::Runs), Some(Role::Viewer), Scope::Read);
        assert!(!ok(&tok(worker(new_id()), &ALL), Action::Read(Read::Runs)));
        // the granted scopes do not stand in for `read`
        let granted = [Scope::RunsReport, Scope::StationsServe];
        assert!(!ok(
            &tok(sa(Role::Viewer), &granted),
            Action::Read(Read::Runs)
        ));
    }

    #[test]
    fn granted_scopes_are_within_reach_of_granted_service_accounts_only() {
        use Scope::*;
        let runs = [Purpose::Runs];
        let both = [Purpose::Runs, Purpose::Serves];
        assert_eq!(
            scope_ceiling_with_grants(&sa(Role::Viewer), &runs),
            [Read, RunsReport]
        );
        assert_eq!(
            scope_ceiling_with_grants(&sa(Role::Viewer), &both),
            [Read, RunsReport, StationsServe]
        );
        assert_eq!(scope_ceiling_with_grants(&sa(Role::Viewer), &[]), [Read]);
        for actor in [user(Role::Owner), worker(new_id()), Actor::System] {
            assert_eq!(
                scope_ceiling_with_grants(&actor, &both),
                scope_ceiling(&actor),
                "{actor:?}"
            );
        }
        // the ceiling without grants is unchanged
        assert_eq!(scope_ceiling(&sa(Role::Admin)), ALL);
        // a serves grant does not reach runs:report, nor a runs grant stations:serve
        assert_eq!(
            scopes_over_ceiling_with_grants(
                &sa(Role::Viewer),
                &runs,
                None,
                &[Read, RunsReport, StationsServe]
            ),
            [StationsServe]
        );
        // an admin's token (five scopes) may make a granted scope: no User's token carries one
        let admin_token = Credential::Token {
            id: new_id(),
            scopes: ALL.to_vec(),
        };
        assert!(
            scopes_over_ceiling_with_grants(
                &sa(Role::Viewer),
                &runs,
                Some(&admin_token),
                &[Read, RunsReport]
            )
            .is_empty()
        );
        // the role scopes still stay within the creating token's
        let narrow = Credential::Token {
            id: new_id(),
            scopes: vec![Admin],
        };
        assert_eq!(
            scopes_over_ceiling_with_grants(
                &sa(Role::Viewer),
                &runs,
                Some(&narrow),
                &[Read, RunsReport]
            ),
            [Read]
        );
        assert_eq!(
            scopes_over_ceiling(&sa(Role::Admin), None, &[RunsReport]),
            [RunsReport]
        );
    }

    #[test]
    fn a_scope_never_widens_the_holder() {
        // §8.4: both the holder and the Scopes must allow it
        let t = tok(user(Role::Viewer), &ALL);
        assert!(!ok(&t, Action::SubmitWorkOrder));
        assert!(!ok(&t, Action::BuildFloors));
        assert!(ok(&t, Action::Read(Read::Users)));
    }
}
