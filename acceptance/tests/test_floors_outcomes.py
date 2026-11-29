"""Floors, Revisions, Groups, Stations and Outcomes (domain §1.7-1.11, §2, §8.1; SPEC §5.3-5.4)."""
import uuid


from support.client import field_error, problem_check
from support.marks import case
from support.world import make_floor, submit


@case("S5", "D2.2.1 D1.8: creating a Floor creates Revision 1 holding only its top group, as Default; name is unique (409)")
def test_create_floor(app):
    a = app.admin
    n = "f-" + uuid.uuid4().hex[:8]
    f = a.ok(a.post("/floors", {"name": n}), 201)
    rev = a.ok(a.get(f"/floor_revisions/{f['default_revision_id']}"))
    assert rev["number"] == 1 and rev["is_default"] and rev["from_revision_id"] is None and rev["frozen_at"] is None
    assert len(rev["groups"]) == 1 and rev["stations"] == [] and rev["groups"][0]["parent_group_id"] is None
    problem_check(a.post("/floors", {"name": n}), 409, "conflict")


@case("S5", "D2.1 D1.10 D1.11: tree rules: the first Station of a group becomes its Root; keys follow the pattern; names unique per Revision")
def test_group_station_rules(app):
    fl = make_floor(app, workers=False)
    a = app.admin
    tree = a.ok(a.get(f"/floor_revisions/{fl.rev_id}"))
    grp = {g["name"]: g for g in tree["groups"]}
    assert grp["impl"]["root_station_id"] == fl.stations["impl-manager"] and grp["impl"]["parent_group_id"] == fl.groups["top"]
    for bad in ["Build", "1x", "has space", "a" * 65, ""]:
        assert a.post("/stations", {"name": bad, "group_id": fl.groups["impl"]}).status_code == 422, bad
    problem_check(a.post("/stations", {"name": "build", "group_id": fl.groups["plan"]}), 409, "conflict")
    problem_check(a.post("/station_groups", {"name": "impl", "parent_group_id": fl.groups["top"]}), 409, "conflict")
    assert 400 <= a.post("/stations", {"name": "z", "group_id": fl.groups["impl"], "work_limit": 1}).status_code < 500


@case("S5", "D2.1: Sends To is derived: the Root sends to the other Stations of its group and the Roots of child groups; others to none; tree order of lists")
def test_sends_to_and_order(app):
    fl = make_floor(app, workers=False)
    a = app.admin
    by = {s["name"]: s for s in a.ok(a.get(f"/floor_revisions/{fl.rev_id}"))["stations"]}
    S = fl.stations
    assert set(by["manager"]["sends_to_ids"]) == {S["impl-manager"], S["plan-manager"]}
    assert set(by["impl-manager"]["sends_to_ids"]) == {S["build"], S["review"]}
    assert set(by["plan-manager"]["sends_to_ids"]) == {S["research"]}
    assert by["build"]["sends_to_ids"] == [] and by["review"]["sends_to_ids"] == []
    names = [s["name"] for s in a.ok(a.get(f"/floor_revisions/{fl.rev_id}"))["stations"]]
    # D2.1: position, then name, then id; make_floor leaves every position 0, so by name within the group
    assert names.index("manager") < names.index("build") < names.index("impl-manager") < names.index("review")


@case("S5", "D2.1 R-PAGE: lists of groups and Stations are ordered by position, then name, then id")
def test_position_order(app):
    fl = make_floor(app, workers=False, layout={"top": (None, ["root"]), "g": ("top", ["g-root"])})
    a = app.admin
    for name, pos in [("c", 2), ("b", 1), ("a", 1), ("z", 0)]:
        a.ok(a.post("/stations", {"name": name, "group_id": fl.groups["g"], "position": pos}), 201)
    got = [s["name"] for s in a.pages("/stations", group_id=fl.groups["g"], limit=2)]
    assert got[-4:] == ["z", "a", "b", "c"] and set(got) == {"g-root", "z", "a", "b", "c"}


@case("S5", "D2.2.2: forking copies groups and Stations (names, positions, Roots) as new records; from_revision recorded; not Default, not frozen")
def test_fork(app):
    fl = make_floor(app, workers=False)
    a = app.admin
    fork = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    assert fork["number"] == 2 and fork["from_revision_id"] == fl.rev_id and not fork["is_default"] and fork["frozen_at"] is None
    old = a.ok(a.get(f"/floor_revisions/{fl.rev_id}"))
    assert {s["id"] for s in fork["stations"]}.isdisjoint({s["id"] for s in old["stations"]})
    assert {g["id"] for g in fork["groups"]}.isdisjoint({g["id"] for g in old["groups"]})
    norm = lambda t: sorted((s["name"], s["position"], s["is_root"]) for s in t["stations"])
    assert norm(fork) == norm(old)
    again = a.ok(a.post("/floor_revisions", {"from_revision_id": fork["id"]}), 201)  # a fork may be forked again
    assert again["number"] == 3 and again["from_revision_id"] == fork["id"]
    assert fork["id"] in {r["id"] for r in a.pages("/floor_revisions", floor_id=fl.id)}


@case("S5", "D2.2.3 D1.9: submitting the first Work Order freezes the Revision: every change is refused 409 revision_frozen; forking a frozen one is allowed")
def test_frozen(app):
    fl = make_floor(app, workers=False)
    a, m = app.admin, app.user("member")
    assert a.ok(a.get(f"/floor_revisions/{fl.rev_id}"))["frozen_at"] is None
    submit(m, fl)
    assert a.ok(a.get(f"/floor_revisions/{fl.rev_id}"))["frozen_at"] is not None
    S, G = fl.stations, fl.groups
    for r in [a.post("/stations", {"name": "late", "group_id": G["impl"]}), a.patch(f"/stations/{S['build']}", {"position": 5}),
              a.patch(f"/stations/{S['build']}", {"name": "builder"}), a.delete(f"/stations/{S['review']}"),
              a.post("/station_groups", {"name": "late", "parent_group_id": G["top"]}), a.patch(f"/station_groups/{G['impl']}", {"position": 3})]:
        problem_check(r, 409, "revision_frozen")
    assert a.post("/floor_revisions", {"from_revision_id": fl.rev_id}).status_code == 201


@case("S5", "D2.2.3: a Station with a Station Worker MUST NOT be deleted (409) even when not frozen; deleting a Root with siblings, or non-empty/top groups, is refused")
def test_delete_rules(app):
    fl = make_floor(app)
    a = app.admin
    problem_check(a.delete(f"/stations/{fl.stations['build']}"), 409, "conflict")  # has a Worker
    fl2 = make_floor(app, workers=False)
    problem_check(a.delete(f"/stations/{fl2.stations['impl-manager']}"), 409, "conflict")  # root while others exist
    problem_check(a.delete(f"/station_groups/{fl2.groups['impl']}"), 409, "conflict")        # not empty
    problem_check(a.delete(f"/station_groups/{fl2.groups['top']}"), 409, "conflict")         # top group
    assert a.delete(f"/stations/{fl2.stations['build']}").status_code == 204
    assert a.get(f"/stations/{fl2.stations['build']}").status_code == 404


@case("S5", "D2.3.1 D2.3.3: Default Revision: set by admin+, must belong to the Floor (422) and have a Root Station in every group (409)")
def test_default_revision(app):
    fl = make_floor(app, workers=False)
    a = app.admin
    other = make_floor(app, workers=False)
    field_error(a.patch(f"/floors/{fl.id}", {"default_revision_id": other.rev_id}), "/default_revision_id", "invalid_reference")
    fork = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    a.ok(a.post("/station_groups", {"name": "empty", "parent_group_id": [x for x in fork["groups"] if x["parent_group_id"] is None][0]["id"]}), 201)
    problem_check(a.patch(f"/floors/{fl.id}", {"default_revision_id": fork["id"]}), 409, "invalid_state")
    fork2 = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    assert a.ok(a.patch(f"/floors/{fl.id}", {"default_revision_id": fork2["id"]}))["default_revision_id"] == fork2["id"]
    assert a.ok(a.get(f"/floor_revisions/{fork2['id']}"))["is_default"] is True


@case("S5", "D2.3.2 D2.3.3: a Work Order runs on the named Revision or, without one, the Default at submission time; its Revision never changes; an incomplete Revision is refused")
def test_submit_revision_choice(app):
    fl = make_floor(app, workers=False)
    a, m = app.admin, app.user("member")
    fork = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    wo1 = submit(m, fl)
    assert wo1["floor_revision_id"] == fl.rev_id
    wo2 = submit(m, fl, floor_revision_id=fork["id"])
    assert wo2["floor_revision_id"] == fork["id"]
    a.ok(a.patch(f"/floors/{fl.id}", {"default_revision_id": fork["id"]}))
    assert m.ok(m.get(f"/work_orders/{wo1['id']}"))["floor_revision_id"] == fl.rev_id
    assert submit(m, fl)["floor_revision_id"] == fork["id"]
    bad = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    a.ok(a.post("/station_groups", {"name": "rootless", "parent_group_id": bad["groups"][0]["id"]}), 201)
    problem_check(m.post("/work_orders", {"floor_id": fl.id, "floor_revision_id": bad["id"], "title": "t", "request": "r", "budget_nano": "5"}), 409, "invalid_state")


@case("S5", "D2.2.4 D1.11: Revisions share nothing but names; deleting/renaming in one Revision does not touch another")
def test_revisions_are_independent(app):
    fl = make_floor(app, workers=False)
    a = app.admin
    fork = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    fb = [s for s in fork["stations"] if s["name"] == "build"][0]
    a.ok(a.patch(f"/stations/{fb['id']}", {"name": "builder", "position": 3}))
    orig = a.ok(a.get(f"/stations/{fl.stations['build']}"))
    assert orig["name"] == "build" and orig["position"] != 3


@case("S5", "D8.1 D8.4: building Floors needs admin+ and the floors:write scope; members and read-only tokens are 403; everyone reads")
def test_build_floors_rights(app):
    m, v = app.user("member"), app.user("viewer")
    a = app.admin
    for who in (m, v):
        problem_check(who.post("/floors", {"name": "x" + uuid.uuid4().hex[:6]}), 403, "forbidden")
        assert who.get("/floors").status_code == 200
    ro_admin = app.user("admin", scopes=["read", "work"])
    problem_check(ro_admin.post("/floors", {"name": "y" + uuid.uuid4().hex[:6]}), 403, "forbidden")
    assert a.post("/floors", {"name": "z" + uuid.uuid4().hex[:6]}).status_code == 201


@case("S5", "D1.7 D10 D8.1: Outcomes: create/get/patch/list, null clears `now`/`description`, limits 200/100000 enforced and never truncated; viewers cannot write")
def test_outcomes(app):
    m, v = app.user("member"), app.user("viewer")
    o = m.ok(m.post("/outcomes", {"name": "Launch", "now": "planning", "description": "d" * 100000}), 201)
    assert o["kind"] == "outcome" and len(o["description"]) == 100000
    assert m.ok(m.patch(f"/outcomes/{o['id']}", {"now": None}))["now"] is None
    assert v.ok(v.get(f"/outcomes/{o['id']}"))["name"] == "Launch"
    field_error(m.post("/outcomes", {"name": "n" * 201}), "/name", "too_long")
    field_error(m.post("/outcomes", {"name": "ok", "now": "n" * 201}), "/now", "too_long")
    e = field_error(m.post("/outcomes", {"name": "ok", "description": "d" * 100001}), "/description", "too_long")
    assert e["limit"] == 100000
    problem_check(v.post("/outcomes", {"name": "no"}), 403, "forbidden")
    problem_check(m.patch(f"/outcomes/{o['id']}", {"name": None}), 422, "invalid_field")
    assert o["id"] in {x["id"] for x in v.pages("/outcomes")}


@case("S5", "D8.4: outcomes:write scope is required to write Outcomes even for a member")
def test_outcome_scope(app):
    m = app.user("member", scopes=["read", "work"])
    problem_check(m.post("/outcomes", {"name": "x"}), 403, "forbidden")
