from support.client import field_error, problem_check
from support.marks import case
from support.world import child, make_floor, submit


def events(a, wo_id):
    return a.pages(f"/work_orders/{wo_id}/history")


def last_seq(a, wo_id):
    return events(a, wo_id)[-1]["seq"]


def move(w, item_id, frm, to, key=None):
    return w.put(f"/work_items/{item_id}/cursor", {"from": frm, "to": to}, key=key)


@case("S11", "R-CURSOR D6: a Work Item's cursor moves forward by compare-and-set, by its supplying Station only; each move is a cursor_moved History Event")
def test_cursor(app):
    fl = make_floor(app)
    member = app.user("member")
    wo = submit(member, fl)
    mgr = fl.workers["manager"]
    assert wo["cursor"] == 0
    first = last_seq(app.admin, wo["id"])
    moved = mgr.ok(move(mgr, wo["id"], 0, first))
    assert moved["cursor"] == first
    ev = events(app.admin, wo["id"])[-1]
    assert ev["kind"] == "cursor_moved" and ev["work_item_id"] == wo["id"]
    assert ev["actor_station_id"] == fl.stations["manager"] and ev["detail"] == {"from": 0, "to": first}
    n = len(events(app.admin, wo["id"]))
    assert mgr.ok(move(mgr, wo["id"], 0, first))["cursor"] == first
    assert len(events(app.admin, wo["id"])) == n
    problem_check(move(mgr, wo["id"], 0, first + 1), 409, "conflict")
    field_error(move(mgr, wo["id"], first, first - 1), "/to", "out_of_range")
    field_error(move(mgr, wo["id"], first, last_seq(app.admin, wo["id"]) + 1), "/to", "out_of_range")
    problem_check(move(member, wo["id"], first, first + 1), 403, "forbidden")
    problem_check(move(fl.workers["build"], wo["id"], first, first + 1), 404, "not_found")
    assert app.admin.ok(app.admin.get(f"/work_orders/{wo['id']}"))["cursor"] == first


@case("S11", "R-REPOSITORY D6 D8: a Repository is created by a Work Item's supplying Station in its Work Order, unique by name, listed for whoever reads the Work Order, with repository_created in History")
def test_repositories(app):
    fl = make_floor(app)
    member = app.user("member")
    wo = submit(member, fl)
    mgr, imp = fl.workers["manager"], fl.workers["impl-manager"]
    kid = child(mgr, fl, wo["id"])
    app_repo = imp.ok(imp.post(f"/work_items/{kid['id']}/repositories", {"name": "app", "deliverable": True}), 201)
    assert {k: app_repo[k] for k in ("kind", "work_order_id", "name", "deliverable")} == {
        "kind": "repository", "work_order_id": wo["id"], "name": "app", "deliverable": True}
    ev = events(app.admin, wo["id"])[-1]
    assert ev["kind"] == "repository_created" and ev["work_item_id"] == kid["id"]
    assert ev["actor_station_id"] == fl.stations["impl-manager"]
    assert ev["detail"] == {"repository_id": app_repo["id"], "name": "app", "deliverable": True}
    notes = mgr.ok(mgr.post(f"/work_items/{wo['id']}/repositories", {"name": "notes"}), 201)
    assert notes["deliverable"] is False
    problem_check(mgr.post(f"/work_items/{wo['id']}/repositories", {"name": "app"}), 409, "conflict")
    field_error(mgr.post(f"/work_items/{wo['id']}/repositories", {"name": "a.git"}), "/name", "invalid_format")
    problem_check(mgr.post(f"/work_items/{kid['id']}/repositories", {"name": "x"}), 403, "forbidden")
    problem_check(member.post(f"/work_items/{wo['id']}/repositories", {"name": "x"}), 403, "forbidden")
    for reader in (app.user("viewer"), member, mgr, imp):
        assert [r["name"] for r in reader.pages(f"/work_orders/{wo['id']}/repositories")] == ["app", "notes"]
    assert [r["name"] for r in member.pages(f"/work_orders/{wo['id']}/repositories", deliverable="true")] == ["app"]
    assert [r["name"] for r in member.pages(f"/work_orders/{wo['id']}/repositories", limit=1)] == ["app", "notes"]
    problem_check(fl.workers["build"].get(f"/work_orders/{wo['id']}/repositories"), 404, "not_found")
