use super::{
    error::{FieldCode, FieldError},
    text::{self, Key},
};
use serde::{Deserialize, Serialize};

pub const TITLE_MAX: usize = 200;
pub const JOB_MAX: usize = 500;
pub const PROMPT_MAX: usize = 10_000;
pub const HARNESS_MAX: usize = 64;
pub const MODEL_MAX: usize = 200;
pub const EFFORT_MAX: usize = 32;
pub const WHEN_MAX: usize = 500;
pub const COST_HINT_MAX: usize = 200;
/// Bytes of `harness_settings` serialized as compact JSON.
pub const HARNESS_SETTINGS_MAX: usize = 65_536;

/// `{}`: a profile's `harness_settings` when none are given.
pub fn no_harness_settings() -> serde_json::Value {
    serde_json::Value::Object(serde_json::Map::new())
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Profile {
    pub name: String,
    pub harness: String,
    /// That harness's settings, opaque to Matara: the runner's adapter for the harness reads them.
    #[serde(default = "no_harness_settings")]
    pub harness_settings: serde_json::Value,
    pub model: String,
    pub effort: Option<String>,
    pub when: String,
    pub cost_hint: Option<String>,
    pub recommended: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct StationConfig {
    pub title: Option<String>,
    pub job: Option<String>,
    pub prompt: Option<String>,
    pub profiles: Vec<Profile>,
    pub skills: Vec<String>,
}

pub fn check_texts(
    title: Option<&str>,
    job: Option<&str>,
    prompt: Option<&str>,
    errors: &mut Vec<FieldError>,
) {
    for (pointer, field, value, max) in [
        ("/title", "title", title, TITLE_MAX),
        ("/job", "job", job, JOB_MAX),
        ("/prompt", "prompt", prompt, PROMPT_MAX),
    ] {
        if let Some(v) = value
            && let Err(e) = text::optional(pointer, field, v, max)
        {
            errors.push(e);
        }
    }
}

pub fn check_profiles(profiles: &[Profile], errors: &mut Vec<FieldError>) {
    let mut seen: Vec<&str> = Vec::new();
    for (i, p) in profiles.iter().enumerate() {
        let at = |f: &str| format!("/profiles/{i}/{f}");
        match Key::parse(&at("name"), "name", &p.name) {
            Ok(_) if seen.contains(&p.name.as_str()) => errors.push(FieldError::invalid_format(
                &at("name"),
                format!("profile name {} is used twice", p.name),
            )),
            Ok(_) => seen.push(&p.name),
            Err(e) => errors.push(e),
        }
        for (field, value, max) in [
            ("harness", &p.harness, HARNESS_MAX),
            ("model", &p.model, MODEL_MAX),
            ("when", &p.when, WHEN_MAX),
        ] {
            if let Err(e) = text::required(&at(field), field, value, max) {
                errors.push(e);
            }
        }
        if !p.harness_settings.is_object() {
            errors.push(FieldError::invalid_format(
                &at("harness_settings"),
                "harness_settings must be an object",
            ));
        } else if p.harness_settings.to_string().len() > HARNESS_SETTINGS_MAX {
            errors.push(FieldError {
                limit: Some(HARNESS_SETTINGS_MAX),
                ..FieldError::new(
                    at("harness_settings"),
                    FieldCode::TooLong,
                    format!(
                        "harness_settings must be at most {HARNESS_SETTINGS_MAX} bytes as JSON"
                    ),
                )
            });
        }
        for (field, value, max) in [
            ("effort", &p.effort, EFFORT_MAX),
            ("cost_hint", &p.cost_hint, COST_HINT_MAX),
        ] {
            if let Some(v) = value
                && let Err(e) = text::optional(&at(field), field, v, max)
            {
                errors.push(e);
            }
        }
    }
    let recommended = profiles.iter().filter(|p| p.recommended).count();
    if !profiles.is_empty() && recommended != 1 {
        errors.push(FieldError::invalid_format(
            "/profiles",
            format!("exactly one profile must be recommended, found {recommended}"),
        ));
    }
}

pub fn recommended(profiles: &[Profile]) -> Option<&Profile> {
    profiles.iter().find(|p| p.recommended)
}

/// The harness a Work Item runs with: that of its profile, else of the Station's recommended profile, else of its
/// first; `None` when the Station has no profiles. As the operator has picked it (ADR-0024).
pub fn harness_for<'a>(profiles: &'a [Profile], profile: Option<&str>) -> Option<&'a str> {
    profile
        .and_then(|name| profiles.iter().find(|p| p.name == name))
        .or_else(|| recommended(profiles))
        .or_else(|| profiles.first())
        .map(|p| p.harness.as_str())
}

pub fn resolve_profile(
    profiles: &[Profile],
    requested: Option<&str>,
    pointer: &str,
) -> Result<Option<String>, FieldError> {
    match requested {
        None => Ok(recommended(profiles).map(|p| p.name.clone())),
        Some(name) if profiles.iter().any(|p| p.name == name) => Ok(Some(name.to_owned())),
        Some(name) => Err(FieldError::new(
            pointer,
            FieldCode::InvalidReference,
            format!("the supplying Station has no profile named {name:?}"),
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(name: &str, recommended: bool) -> Profile {
        Profile {
            name: name.to_owned(),
            harness: "claude_code".to_owned(),
            harness_settings: no_harness_settings(),
            model: "m".to_owned(),
            effort: None,
            when: "w".to_owned(),
            cost_hint: None,
            recommended,
        }
    }

    #[test]
    fn the_harness_is_the_profiles_else_the_recommended_ones_else_the_firsts() {
        let mut a = p("a", false);
        a.harness = "codex".to_owned();
        let mut b = p("b", true);
        b.harness = "claude_code".to_owned();
        let both = [a.clone(), b];
        assert_eq!(harness_for(&both, Some("a")), Some("codex"));
        assert_eq!(harness_for(&both, None), Some("claude_code"));
        assert_eq!(harness_for(&both, Some("gone")), Some("claude_code"));
        assert_eq!(harness_for(&[a], None), Some("codex"), "none recommended");
        assert_eq!(harness_for(&[], Some("a")), None);
    }

    fn errors_of(profiles: &[Profile]) -> Vec<FieldError> {
        let mut e = Vec::new();
        check_profiles(profiles, &mut e);
        e
    }

    #[test]
    fn station_1_11_an_empty_list_is_valid_and_a_non_empty_one_has_exactly_one_recommended() {
        assert!(errors_of(&[]).is_empty());
        assert!(errors_of(&[p("a", true), p("b", false)]).is_empty());
        for bad in [vec![p("a", false)], vec![p("a", true), p("b", true)]] {
            let e = errors_of(&bad);
            assert_eq!(e.len(), 1, "{e:?}");
            assert_eq!(e[0].pointer, "/profiles");
            assert_eq!(e[0].code, FieldCode::InvalidFormat);
        }
    }

    #[test]
    fn station_1_11_profile_names_are_keys_unique_within_the_station() {
        let e = errors_of(&[p("a", true), p("a", false)]);
        assert_eq!(e[0].pointer, "/profiles/1/name");
        let e = errors_of(&[p("Not A Key", true)]);
        assert_eq!(e[0].pointer, "/profiles/0/name");
    }

    #[test]
    fn station_1_11_profile_texts_follow_their_limits_and_are_opaque() {
        let mut long = p("a", true);
        long.harness = "h".repeat(HARNESS_MAX + 1);
        long.model = String::new();
        long.effort = Some("e".repeat(EFFORT_MAX + 1));
        long.when = "w".repeat(WHEN_MAX + 1);
        long.cost_hint = Some("c".repeat(COST_HINT_MAX + 1));
        let got: Vec<(String, FieldCode)> = errors_of(&[long])
            .into_iter()
            .map(|e| (e.pointer, e.code))
            .collect();
        assert_eq!(
            got,
            [
                ("/profiles/0/harness".to_owned(), FieldCode::TooLong),
                ("/profiles/0/model".to_owned(), FieldCode::Required),
                ("/profiles/0/when".to_owned(), FieldCode::TooLong),
                ("/profiles/0/effort".to_owned(), FieldCode::TooLong),
                ("/profiles/0/cost_hint".to_owned(), FieldCode::TooLong),
            ]
        );
        let mut odd = p("a", true);
        odd.harness = "no-such-harness ✨".to_owned();
        odd.model = "anything at all".to_owned();
        assert!(errors_of(&[odd]).is_empty());
    }

    #[test]
    fn profile_harness_settings_are_an_opaque_object_of_bounded_size() {
        let mut claude = p("a", true);
        claude.harness_settings = serde_json::json!({
            "settings_json": {"permissions": {"allow": ["Bash"]}},
            "subagents": false,
            "builtin_skills": ["loop", "code-review"],
        });
        assert!(errors_of(&[claude]).is_empty());
        let mut anything = p("a", true);
        anything.harness_settings = serde_json::json!({"no": {"such": ["setting"]}});
        assert!(errors_of(&[anything]).is_empty());
        for bad in [
            serde_json::json!([]),
            serde_json::json!("x"),
            serde_json::Value::Null,
        ] {
            let mut q = p("a", true);
            q.harness_settings = bad;
            let e = errors_of(&[q]);
            assert_eq!(
                (e[0].pointer.as_str(), e[0].code),
                ("/profiles/0/harness_settings", FieldCode::InvalidFormat)
            );
        }
        let mut big = p("a", true);
        big.harness_settings = serde_json::json!({ "x": "y".repeat(HARNESS_SETTINGS_MAX) });
        let e = errors_of(&[big]);
        assert_eq!(
            (e[0].pointer.as_str(), e[0].code, e[0].limit),
            (
                "/profiles/0/harness_settings",
                FieldCode::TooLong,
                Some(HARNESS_SETTINGS_MAX)
            )
        );
    }

    #[test]
    fn profile_stored_without_harness_settings_reads_as_an_empty_object() {
        let old: Profile = serde_json::from_value(serde_json::json!({
            "name": "a", "harness": "claude_code", "model": "m", "effort": null, "when": "w",
            "cost_hint": null, "recommended": true,
        }))
        .unwrap();
        assert_eq!(old.harness_settings, no_harness_settings());
    }

    #[test]
    fn station_1_11_title_job_prompt_limits_count_code_points() {
        let mut e = Vec::new();
        let ok = "é".repeat(PROMPT_MAX);
        check_texts(
            Some(&"é".repeat(TITLE_MAX)),
            Some(&"é".repeat(JOB_MAX)),
            Some(&ok),
            &mut e,
        );
        assert!(e.is_empty());
        check_texts(
            Some(&"x".repeat(TITLE_MAX + 1)),
            Some(&"x".repeat(JOB_MAX + 1)),
            Some(&"x".repeat(PROMPT_MAX + 1)),
            &mut e,
        );
        let got: Vec<(&str, Option<usize>)> =
            e.iter().map(|e| (e.pointer.as_str(), e.limit)).collect();
        assert_eq!(
            got,
            [
                ("/title", Some(200)),
                ("/job", Some(500)),
                ("/prompt", Some(10_000))
            ]
        );
    }

    #[test]
    fn profile_without_a_name_the_recommended_one_is_used_and_none_without_profiles() {
        let ps = [p("fast", false), p("standard", true)];
        assert_eq!(
            resolve_profile(&ps, None, "/profile"),
            Ok(Some("standard".into()))
        );
        assert_eq!(
            resolve_profile(&ps, Some("fast"), "/profile"),
            Ok(Some("fast".into()))
        );
        let e = resolve_profile(&ps, Some("slow"), "/profile").unwrap_err();
        assert_eq!(
            (e.pointer.as_str(), e.code),
            ("/profile", FieldCode::InvalidReference)
        );
        assert_eq!(resolve_profile(&[], None, "/profile"), Ok(None));
        assert!(resolve_profile(&[], Some("x"), "/profile").is_err());
    }
}
