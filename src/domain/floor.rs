//! A Floor Revision as a tree (domain §2.1, SPEC §2.2): its order, **Sends To** (derived, never stored), validity
//! and the plan of a fork. Pure: the store loads a `Tree`, the functions here decide.

use super::{ids::Uuid, station::StationConfig};
use std::collections::HashMap;

/// Bytes of a Revision's `runtime` serialized as compact JSON (as `harness_settings`).
pub const RUNTIME_MAX: usize = 65_536;

/// A Revision's `runtime`: an object, keyed by the name of the component that reads it, of at most 64 KiB as JSON.
/// What is inside is the component's business; Matara looks no further.
pub fn check_runtime(runtime: &serde_json::Value, errors: &mut Vec<super::error::FieldError>) {
    use super::error::{FieldCode, FieldError};
    if !runtime.is_object() {
        errors.push(FieldError::invalid_format(
            "/runtime",
            "runtime must be an object",
        ));
    } else if runtime.to_string().len() > RUNTIME_MAX {
        errors.push(FieldError {
            limit: Some(RUNTIME_MAX),
            ..FieldError::new(
                "/runtime",
                FieldCode::TooLong,
                format!("runtime must be at most {RUNTIME_MAX} bytes as JSON"),
            )
        });
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Group {
    pub id: Uuid,
    /// `None` exactly for the top group.
    pub parent: Option<Uuid>,
    pub name: String,
    pub root_station: Option<Uuid>,
    pub position: i32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Station {
    pub id: Uuid,
    pub group: Uuid,
    pub name: String,
    pub position: i32,
    pub config: StationConfig,
}

/// The groups and Stations of one Revision, in any order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Tree {
    pub top: Uuid,
    pub groups: Vec<Group>,
    pub stations: Vec<Station>,
}

fn group_key(g: &Group) -> (i32, &str, Uuid) {
    (g.position, g.name.as_str(), g.id)
}

fn station_key(s: &Station) -> (i32, &str, Uuid) {
    (s.position, s.name.as_str(), s.id)
}

impl Tree {
    /// Direct child groups of `parent`, by position, name, id.
    fn children(&self, parent: Uuid) -> Vec<&Group> {
        let mut v: Vec<&Group> = self
            .groups
            .iter()
            .filter(|g| g.parent == Some(parent))
            .collect();
        v.sort_by_key(|g| group_key(g));
        v
    }

    /// Stations directly in `group`, by position, name, id.
    fn stations_in(&self, group: Uuid) -> Vec<&Station> {
        let mut v: Vec<&Station> = self.stations.iter().filter(|s| s.group == group).collect();
        v.sort_by_key(|s| station_key(s));
        v
    }

    /// Depth-first from the top group; siblings by position, name, id.
    pub fn ordered_groups(&self) -> Vec<&Group> {
        let mut out = Vec::with_capacity(self.groups.len());
        let mut stack: Vec<&Group> = self.groups.iter().filter(|g| g.id == self.top).collect();
        while let Some(g) = stack.pop() {
            out.push(g);
            // pushed reversed so the first child is popped first
            stack.extend(self.children(g.id).into_iter().rev());
        }
        out
    }

    /// Tree order: a group's Stations, then the Stations of its subgroups, depth-first.
    pub fn ordered_stations(&self) -> Vec<&Station> {
        self.ordered_groups()
            .into_iter()
            .flat_map(|g| self.stations_in(g.id))
            .collect()
    }

    /// Sends To of `station`, in §2.1 order: if it is its group's Root Station, the other Stations directly in the
    /// group (position, name, id), then the Root Station of every child group (in group order); else nothing.
    pub fn sends_to(&self, station: Uuid) -> Vec<Uuid> {
        let Some(s) = self.stations.iter().find(|s| s.id == station) else {
            return Vec::new();
        };
        let Some(g) = self.groups.iter().find(|g| g.id == s.group) else {
            return Vec::new();
        };
        if g.root_station != Some(station) {
            return Vec::new();
        }
        let mut out: Vec<Uuid> = self
            .stations_in(g.id)
            .into_iter()
            .filter(|o| o.id != station)
            .map(|o| o.id)
            .collect();
        out.extend(
            self.children(g.id)
                .into_iter()
                .filter_map(|c| c.root_station),
        );
        out
    }

    /// Sends To of every Station at once.
    pub fn sends_to_all(&self) -> HashMap<Uuid, Vec<Uuid>> {
        self.stations
            .iter()
            .map(|s| (s.id, self.sends_to(s.id)))
            .collect()
    }

    /// Groups without a Root Station: a Revision with any is unusable (§2.3.3).
    pub fn groups_without_root(&self) -> Vec<Uuid> {
        self.ordered_groups()
            .into_iter()
            .filter(|g| g.root_station.is_none())
            .map(|g| g.id)
            .collect()
    }

    pub fn is_complete(&self) -> bool {
        self.groups_without_root().is_empty()
    }

    /// The copy a fork makes (§2.2.2): every group and Station as a new record with a new id from `new_id`, names,
    /// positions kept, parent, root and group ids remapped. Groups come parent before child.
    pub fn fork(&self, mut new_id: impl FnMut() -> Uuid) -> Tree {
        let groups = self.ordered_groups();
        let g_map: HashMap<Uuid, Uuid> = groups.iter().map(|g| (g.id, new_id())).collect();
        let s_map: HashMap<Uuid, Uuid> = self.stations.iter().map(|s| (s.id, new_id())).collect();
        Tree {
            top: g_map[&self.top],
            groups: groups
                .iter()
                .map(|g| Group {
                    id: g_map[&g.id],
                    parent: g.parent.map(|p| g_map[&p]),
                    name: g.name.clone(),
                    root_station: g.root_station.and_then(|r| s_map.get(&r).copied()),
                    position: g.position,
                })
                .collect(),
            stations: self
                .ordered_stations()
                .into_iter()
                .map(|s| Station {
                    id: s_map[&s.id],
                    group: g_map[&s.group],
                    name: s.name.clone(),
                    position: s.position,
                    config: s.config.clone(),
                })
                .collect(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn runtime_is_an_object_of_bounded_size_and_nothing_more() {
        let mut e = Vec::new();
        check_runtime(&serde_json::json!({}), &mut e);
        check_runtime(
            &serde_json::json!({"docker": {"image": "x"}, "a": [1, null]}),
            &mut e,
        );
        assert!(e.is_empty());
        for bad in [
            serde_json::json!([]),
            serde_json::json!("x"),
            serde_json::json!(1),
        ] {
            check_runtime(&bad, &mut e);
        }
        check_runtime(&serde_json::json!({"x": "y".repeat(RUNTIME_MAX)}), &mut e);
        assert_eq!(e.len(), 4);
        assert!(e.iter().all(|f| f.pointer == "/runtime"));
        assert_eq!(e[3].limit, Some(RUNTIME_MAX));
    }

    /// The §2.1 example "Product Development".
    struct Example {
        tree: Tree,
        by_name: HashMap<&'static str, Uuid>,
    }

    fn id(n: u128) -> Uuid {
        Uuid::from_u128(n)
    }

    fn config_of(name: &str) -> StationConfig {
        StationConfig {
            title: Some(format!("Title {name}")),
            job: Some(format!("{name} does work.")),
            prompt: Some(format!("Prompt of {name}")),
            profiles: vec![crate::domain::station::Profile {
                name: "standard".into(),
                harness: "claude_code".into(),
                harness_settings: serde_json::json!({"subagents": false, "builtin_skills": ["loop"]}),
                model: format!("model-{name}"),
                effort: None,
                when: "always".into(),
                cost_hint: Some("1x".into()),
                recommended: true,
            }],
            skills: vec![format!("skill-{name}")],
        }
    }

    fn example() -> Example {
        let mut by_name = HashMap::new();
        let mut groups = Vec::new();
        let mut stations = Vec::new();
        let mut n = 0u128;
        let mut next = || {
            n += 1;
            id(n)
        };
        let layout: [(&str, Option<&str>, &[&str]); 3] = [
            ("product-development", None, &["floor-manager"]),
            (
                "implementation",
                Some("product-development"),
                &["implementation-manager", "build", "review"],
            ),
            (
                "planning",
                Some("product-development"),
                &["planning-manager", "research", "architecture", "qa-design"],
            ),
        ];
        for (g, parent, sts) in layout {
            let gid = next();
            by_name.insert(g, gid);
            let mut root = None;
            for (i, s) in sts.iter().enumerate() {
                let sid = next();
                by_name.insert(*s, sid);
                root = root.or(Some(sid));
                stations.push(Station {
                    id: sid,
                    group: gid,
                    name: (*s).to_owned(),
                    position: i32::try_from(i).unwrap(),
                    config: config_of(s),
                });
            }
            groups.push(Group {
                id: gid,
                parent: parent.map(|p| by_name[p]),
                name: g.to_owned(),
                root_station: root,
                position: 0,
            });
        }
        let top = by_name["product-development"];
        Example {
            tree: Tree {
                top,
                groups,
                stations,
            },
            by_name,
        }
    }

    #[test]
    fn sends_to_follows_the_domain_example() {
        let Example { tree, by_name: n } = example();
        let ids = |names: &[&str]| names.iter().map(|s| n[s]).collect::<Vec<_>>();
        assert_eq!(
            tree.sends_to(n["floor-manager"]),
            ids(&["implementation-manager", "planning-manager"])
        );
        assert_eq!(
            tree.sends_to(n["implementation-manager"]),
            ids(&["build", "review"])
        );
        assert_eq!(
            tree.sends_to(n["planning-manager"]),
            ids(&["research", "architecture", "qa-design"])
        );
        for leaf in ["build", "review", "research", "architecture", "qa-design"] {
            assert!(tree.sends_to(n[leaf]).is_empty(), "{leaf}");
        }
        assert!(tree.sends_to(id(999)).is_empty());
    }

    #[test]
    fn sends_to_is_derived_from_the_root_not_from_position() {
        let Example {
            mut tree,
            by_name: n,
        } = example();
        // make `review` the Root of implementation: the old Root now only receives
        let imp = tree
            .groups
            .iter_mut()
            .find(|g| g.id == n["implementation"])
            .unwrap();
        imp.root_station = Some(n["review"]);
        assert!(tree.sends_to(n["implementation-manager"]).is_empty());
        let mut got = tree.sends_to(n["review"]);
        got.sort();
        let mut want = vec![n["implementation-manager"], n["build"]];
        want.sort();
        assert_eq!(got, want);
        // the parent Root now sends to `review`
        assert!(tree.sends_to(n["floor-manager"]).contains(&n["review"]));
        assert!(
            !tree
                .sends_to(n["floor-manager"])
                .contains(&n["implementation-manager"])
        );
    }

    #[test]
    fn lists_are_in_tree_order_with_position_name_id_ties() {
        let Example {
            mut tree,
            by_name: n,
        } = example();
        let names: Vec<&str> = tree
            .ordered_stations()
            .iter()
            .map(|s| s.name.as_str())
            .collect();
        assert_eq!(
            &names[..4],
            ["floor-manager", "implementation-manager", "build", "review"]
        );
        assert_eq!(names.len(), 8);
        // planning before implementation by position; the group's own Stations come first
        tree.groups
            .iter_mut()
            .find(|g| g.id == n["planning"])
            .unwrap()
            .position = 0;
        tree.groups
            .iter_mut()
            .find(|g| g.id == n["implementation"])
            .unwrap()
            .position = 1;
        let g: Vec<&str> = tree
            .ordered_groups()
            .iter()
            .map(|g| g.name.as_str())
            .collect();
        assert_eq!(g, ["product-development", "planning", "implementation"]);
        // equal positions: name, then id
        for s in &mut tree.stations {
            s.position = 0;
        }
        let names: Vec<&str> = tree
            .ordered_stations()
            .iter()
            .map(|s| s.name.as_str())
            .collect();
        assert_eq!(
            &names[1..5],
            ["architecture", "planning-manager", "qa-design", "research"]
        );
    }

    #[test]
    fn a_group_without_a_root_makes_the_revision_incomplete() {
        let Example {
            mut tree,
            by_name: n,
        } = example();
        assert!(tree.is_complete());
        tree.groups
            .iter_mut()
            .find(|g| g.id == n["planning"])
            .unwrap()
            .root_station = None;
        assert_eq!(tree.groups_without_root(), vec![n["planning"]]);
        assert!(!tree.is_complete());
        // a group without a root sends nothing to its parent's Root
        assert_eq!(
            tree.sends_to(n["floor-manager"]),
            vec![n["implementation-manager"]]
        );
    }

    #[test]
    fn a_fork_copies_everything_with_new_ids_and_remapped_references() {
        let Example { tree, by_name: n } = example();
        let mut counter = 1000u128;
        let fork = tree.fork(|| {
            counter += 1;
            id(counter)
        });
        assert_eq!(fork.groups.len(), 3);
        assert_eq!(fork.stations.len(), 8);
        let old: std::collections::HashSet<Uuid> = tree
            .groups
            .iter()
            .map(|g| g.id)
            .chain(tree.stations.iter().map(|s| s.id))
            .collect();
        assert!(fork.groups.iter().all(|g| !old.contains(&g.id)));
        assert!(fork.stations.iter().all(|s| !old.contains(&s.id)));
        assert_ne!(fork.top, tree.top);
        let g = |name: &str| fork.groups.iter().find(|g| g.name == name).unwrap();
        let s = |name: &str| fork.stations.iter().find(|s| s.name == name).unwrap();
        assert_eq!(g("product-development").parent, None);
        assert_eq!(g("implementation").parent, Some(fork.top));
        assert_eq!(
            g("implementation").root_station,
            Some(s("implementation-manager").id)
        );
        assert_eq!(s("build").group, g("implementation").id);
        assert_eq!(s("review").position, 2);
        for st in &fork.stations {
            assert_eq!(
                st.config,
                config_of(&st.name),
                "revisions_2_2 a fork copies {}",
                st.name
            );
        }
        // parents come before children
        assert_eq!(fork.groups[0].id, fork.top);
        // Sends To has the same shape by name
        let names = |t: &Tree, from: &str| -> Vec<String> {
            let id = t.stations.iter().find(|x| x.name == from).unwrap().id;
            t.sends_to(id)
                .into_iter()
                .map(|i| t.stations.iter().find(|x| x.id == i).unwrap().name.clone())
                .collect()
        };
        for from in ["floor-manager", "implementation-manager", "build"] {
            assert_eq!(names(&fork, from), names(&tree, from), "{from}");
        }
        assert!(n.contains_key("build"));
    }
}
