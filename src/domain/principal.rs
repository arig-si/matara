//! Who is acting (SPEC §3.1). Authentication (S1, S3) resolves it per request; S0 only defines the type.

use super::ids::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Role {
    Viewer,
    Member,
    Admin,
    Owner,
}

impl Role {
    pub fn parse(s: &str) -> Option<Role> {
        match s {
            "viewer" => Some(Role::Viewer),
            "member" => Some(Role::Member),
            "admin" => Some(Role::Admin),
            "owner" => Some(Role::Owner),
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Role::Viewer => "viewer",
            Role::Member => "member",
            Role::Admin => "admin",
            Role::Owner => "owner",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Scope {
    Read,
    Work,
    OutcomesWrite,
    FloorsWrite,
    Admin,
    /// Report `actual` of the Work Items of a Floor the holder runs (ADR-0024).
    RunsReport,
    /// Get Station Worker tokens for the Stations of a Floor the holder serves (ADR-0024).
    StationsServe,
}

impl Scope {
    /// The five scopes of a role; a User's tokens never carry more.
    pub const ALL: [Scope; 5] = [
        Scope::Read,
        Scope::Work,
        Scope::OutcomesWrite,
        Scope::FloorsWrite,
        Scope::Admin,
    ];

    /// The scopes only a Service Account with a Floor grant may carry (ADR-0024).
    pub const GRANTED: [Scope; 2] = [Scope::RunsReport, Scope::StationsServe];

    pub fn parse(s: &str) -> Option<Scope> {
        Scope::ALL
            .into_iter()
            .chain(Scope::GRANTED)
            .find(|k| k.as_str() == s)
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Scope::Read => "read",
            Scope::Work => "work",
            Scope::OutcomesWrite => "outcomes:write",
            Scope::FloorsWrite => "floors:write",
            Scope::Admin => "admin",
            Scope::RunsReport => "runs:report",
            Scope::StationsServe => "stations:serve",
        }
    }
}

/// Who is recorded in a `*_by_kind` / `*_by_id` column: a User or a Service Account (a Station Worker is its
/// Service Account; the System Actor is never recorded this way).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ActorRef {
    User(Uuid),
    ServiceAccount(Uuid),
}

impl ActorRef {
    pub fn kind(self) -> &'static str {
        match self {
            ActorRef::User(_) => "user",
            ActorRef::ServiceAccount(_) => "service_account",
        }
    }

    pub fn id(self) -> Uuid {
        match self {
            ActorRef::User(id) | ActorRef::ServiceAccount(id) => id,
        }
    }

    pub fn from_parts(kind: &str, id: Uuid) -> Option<ActorRef> {
        match kind {
            "user" => Some(ActorRef::User(id)),
            "service_account" => Some(ActorRef::ServiceAccount(id)),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Actor {
    User {
        id: Uuid,
        role: Role,
    },
    /// A Service Account without a Station; its role is never `Owner`.
    ServiceAccount {
        id: Uuid,
        role: Role,
    },
    StationWorker {
        service_account_id: Uuid,
        station_id: Uuid,
        floor_revision_id: Uuid,
    },
    /// Only created inside `app`.
    System,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Credential {
    Session { id: Uuid },
    Token { id: Uuid, scopes: Vec<Scope> },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Principal {
    pub actor: Actor,
    pub credential: Credential,
}

impl Principal {
    /// The `{kind, id}` to record for this principal's writes; `None` for the System Actor.
    pub fn actor_ref(&self) -> Option<ActorRef> {
        match &self.actor {
            Actor::User { id, .. } => Some(ActorRef::User(*id)),
            Actor::ServiceAccount { id, .. } => Some(ActorRef::ServiceAccount(*id)),
            Actor::StationWorker {
                service_account_id, ..
            } => Some(ActorRef::ServiceAccount(*service_account_id)),
            Actor::System => None,
        }
    }

    /// The idempotency owner (ADR-0006): per Actor, not per token. `user:<id>` or `service_account:<id>`
    /// (a Station Worker is its Service Account). The System Actor has none.
    pub fn actor_key(&self) -> Option<String> {
        match &self.actor {
            Actor::User { id, .. } => Some(format!("user:{id}")),
            Actor::ServiceAccount { id, .. } => Some(format!("service_account:{id}")),
            Actor::StationWorker {
                service_account_id, ..
            } => Some(format!("service_account:{service_account_id}")),
            Actor::System => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::ids::new_id;

    #[test]
    fn roles_are_ordered() {
        assert!(
            Role::Viewer < Role::Member && Role::Member < Role::Admin && Role::Admin < Role::Owner
        );
    }

    #[test]
    fn actor_keys_are_per_actor() {
        let id = new_id();
        let cred = Credential::Session { id: new_id() };
        let user = Principal {
            actor: Actor::User {
                id,
                role: Role::Admin,
            },
            credential: cred.clone(),
        };
        assert_eq!(user.actor_key(), Some(format!("user:{id}")));
        let worker = Principal {
            actor: Actor::StationWorker {
                service_account_id: id,
                station_id: new_id(),
                floor_revision_id: new_id(),
            },
            credential: cred.clone(),
        };
        assert_eq!(worker.actor_key(), Some(format!("service_account:{id}")));
        let system = Principal {
            actor: Actor::System,
            credential: cred,
        };
        assert_eq!(system.actor_key(), None);
    }
}
