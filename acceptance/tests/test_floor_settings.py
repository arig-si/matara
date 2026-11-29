"""Floor settings from Gemba's floor.yaml: a profile's harness_settings and a Revision's load_on_start."""
import httpx

from support.client import field_error, problem_check
from support.marks import case
from support.world import make_floor, submit

CLAUDE = {
    "settings_json": {"permissions": {"allow": ["Bash(git:*)"]}},
    "subagents": False,
    "builtin_skills": ["loop", "code-review"],
}


def profile(name, recommended, **kw):
    return {"name": name, "harness": "claude_code", "model": "claude-sonnet-5-5", "effort": None, "when": "always",
            "cost_hint": None, "recommended": recommended, **kw}


@case("S13", "R-HARNESS D2 D10: a profile's harness_settings is an object kept as given ({} when absent, at most 65,536 bytes); anything else is refused")
def test_harness_settings(app):
    fl = make_floor(app, workers=False)
    a = app.admin
    path = f"/stations/{fl.stations['build']}"
    given = [profile("claude", True, harness_settings=CLAUDE), profile("other", False, harness="codex", harness_settings={"any": ["shape"]})]
    assert a.ok(a.patch(path, {"profiles": given}))["profiles"] == given
    absent = a.ok(a.patch(path, {"profiles": [profile("plain", True)]}))["profiles"]
    assert absent[0]["harness_settings"] == {}
    for bad in ([], "x", None, 1):
        field_error(a.patch(path, {"profiles": [profile("p", True, harness_settings=bad)]}), "/profiles/0/harness_settings", "invalid_format")
    big = a.patch(path, {"profiles": [profile("p", True, harness_settings={"x": "y" * 65_536})]})
    assert field_error(big, "/profiles/0/harness_settings", "too_long")["limit"] == 65_536


@case("S13", "R-HARNESS R-LOADONSTART D2: a Station Worker reads its profiles' harness_settings and its Revision's load_on_start; a fork copies both and a frozen Revision keeps them")
def test_worker_reads_and_fork_copies(app, member):
    fl = make_floor(app)
    a = app.admin
    a.ok(a.patch(f"/stations/{fl.stations['build']}", {"profiles": [profile("claude", True, harness_settings=CLAUDE)]}))
    a.ok(a.patch(f"/floor_revisions/{fl.rev_id}", {"load_on_start": ["floor-services", "loop"]}))
    w = fl.workers["build"]
    assert w.ok(w.get(f"/stations/{fl.stations['build']}"))["profiles"][0]["harness_settings"] == CLAUDE
    assert w.ok(w.get(f"/floor_revisions/{fl.rev_id}"))["load_on_start"] == ["floor-services", "loop"]
    submit(member, fl)
    problem_check(a.patch(f"/floor_revisions/{fl.rev_id}", {"load_on_start": []}), 409, "revision_frozen")
    fork = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    assert fork["load_on_start"] == ["floor-services", "loop"]
    build = next(s for s in fork["stations"] if s["name"] == "build")
    assert build["profiles"][0]["harness_settings"] == CLAUDE
    assert a.ok(a.patch(f"/floor_revisions/{fork['id']}", {"load_on_start": ["loop"]}))["load_on_start"] == ["loop"]
    assert a.ok(a.get(f"/floor_revisions/{fl.rev_id}"))["load_on_start"] == ["floor-services", "loop"]


@case("S13", "R-LOADONSTART D2.2 D10: load_on_start (default []) is set by PATCH on an unfrozen Revision: Keys, none twice, at most 25, never checked against the Revision's Skills; it keeps handoff_rounds")
def test_load_on_start(app, member):
    fl = make_floor(app, workers=False)
    a = app.admin
    path = f"/floor_revisions/{fl.rev_id}"
    assert a.ok(a.get(path))["load_on_start"] == []
    r = a.ok(a.patch(path, {"load_on_start": ["floor-services", "loop"]}))
    assert r["load_on_start"] == ["floor-services", "loop"] and r["handoff_rounds"] == 5 and "stations" in r
    assert a.ok(a.patch(path, {"handoff_rounds": 2}))["load_on_start"] == ["floor-services", "loop"]
    bad = a.patch(path, {"load_on_start": ["loop", "Not A Key", "loop"]})
    field_error(bad, "/load_on_start/1", "invalid_format")
    field_error(bad, "/load_on_start/2", "invalid_format")
    field_error(a.patch(path, {"load_on_start": None}), "/load_on_start", "not_allowed")
    field_error(a.patch(path, {"load_on_start": [f"s{i}" for i in range(26)]}), "/load_on_start", "out_of_range")
    problem_check(member.patch(path, {"load_on_start": []}), 403, "forbidden")
    assert a.ok(a.get(path))["load_on_start"] == ["floor-services", "loop"]


@case("S13", "R-HARNESS R-LOADONSTART R-DOCS: OpenAPI documents harness_settings on profiles and load_on_start on the Revision and its PATCH body")
def test_openapi(app):
    doc = httpx.get(app.base + "/rest/v1/openapi.json").json()
    s = doc["components"]["schemas"]
    assert s["ProfileDoc"]["properties"]["harness_settings"]["type"] == "object"
    assert "load_on_start" in s["FloorRevisionOut"]["properties"] and "load_on_start" in s["UpdateRevisionBody"]["properties"]
