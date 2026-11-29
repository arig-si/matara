"""Users, Service Accounts, roles, first Owner (domain §1.1, §1.5, §7.6, §8.1, §8.3)."""
import uuid


from support.client import Rest, field_error, problem_check
from support.marks import case

PW = "long enough password"


def mk_user(a, role="viewer", **kw):
    n = uuid.uuid4().hex[:8]
    return a.ok(a.post("/users", {"name": f"U{n}", "email": f"{n}@example.test", "role": role, **kw}), 201)


@case("S3", "R-OWNER D7.6.2: the first Owner exists from configuration alone (bootstrap email+password) and signs in")
def test_bootstrap_owner(app):
    me = app.admin.ok(app.admin.get("/me"))
    assert me["role"] == "owner" and me["email"] == app.OWNER[0] and me["has_password"] is True
    owners = app.admin.pages("/users", role="owner")
    assert len(owners) == 1


@case("S2", "D8.1 D1.1: only an Owner exists once; creating a User with role owner is refused (422 not_allowed)")
def test_cannot_create_owner(app):
    field_error(app.admin.post("/users", {"name": "x", "email": "o2@example.test", "role": "owner"}), "/role", "not_allowed")


@case("S2", "D1.1 D8.1: create/get/patch User; email is a mutable, non-unique profile attribute")
def test_user_crud_email_not_unique(app):
    a = app.admin
    u1 = a.ok(a.post("/users", {"name": "A", "email": "same@example.test", "role": "member"}), 201)
    u2 = a.ok(a.post("/users", {"name": "B", "email": "same@example.test", "role": "viewer"}), 201)  # not unique
    assert u1["id"] != u2["id"] and u1["kind"] == "user" and u1["status"] == "active" and u1["created_by_id"]
    got = a.ok(a.patch(f"/users/{u1['id']}", {"name": "A2", "email": "other@example.test"}))
    assert got["name"] == "A2" and got["email"] == "other@example.test"
    assert a.ok(a.get(f"/users/{u1['id']}")) == got


@case("S2", "D10 D1.1: name limit 200 and email limit 320 are enforced and never truncated")
def test_user_text_limits(app):
    a = app.admin
    field_error(a.post("/users", {"name": "n" * 201, "role": "viewer"}), "/name", "too_long")
    e = field_error(a.post("/users", {"name": "n", "role": "viewer", "email": "x" * 310 + "@example.test"}), "/email", "too_long")
    assert e["limit"] == 320
    u = a.ok(a.post("/users", {"name": "é" * 200, "role": "viewer"}), 201)  # limit counts code points, not bytes
    assert u["name"] == "é" * 200


@case("S2", "D8.1: viewers read but cannot write; members cannot create Users; admins can; matrix over four roles")
def test_user_management_rights(app):
    viewer, member, admin = app.user("viewer"), app.user("member"), app.user("admin")
    for who in (viewer, member, admin):
        assert who.get("/users").status_code == 200  # everyone reads Users
    problem_check(viewer.post("/users", {"name": "x", "role": "viewer"}), 403, "forbidden")
    problem_check(member.post("/users", {"name": "x", "role": "viewer"}), 403, "forbidden")
    assert admin.post("/users", {"name": "x", "role": "viewer"}).status_code == 201


@case("S2", "D8.1: an admin cannot change an admin's role nor make anyone owner; the Owner can")
def test_role_change_rules(app):
    owner, admin = app.admin, app.user("admin")
    other_admin = mk_user(owner, "admin")
    problem_check(admin.patch(f"/users/{other_admin['id']}", {"role": "member"}), 403, "forbidden")
    v = mk_user(owner, "viewer")
    problem_check(admin.patch(f"/users/{v['id']}", {"role": "owner"}), 403, "forbidden")
    assert admin.ok(admin.patch(f"/users/{v['id']}", {"role": "admin"}))["role"] == "admin"  # up to admin is fine
    assert owner.ok(owner.patch(f"/users/{other_admin['id']}", {"role": "member"}))["role"] == "member"


@case("S2", "D1.1 D7.6.3: handing over ownership makes the target Owner and the previous Owner an admin; always exactly one Owner")
def test_owner_handover(app):
    from support.client import ALL_SCOPES
    owner = app.admin
    me = owner.ok(owner.get("/me"))
    nxt = mk_user(owner, "admin", password=PW)
    out = owner.ok(owner.patch(f"/users/{nxt['id']}", {"role": "owner"}))
    assert out["role"] == "owner"
    assert owner.ok(owner.get(f"/users/{me['id']}"))["role"] == "admin"
    assert len(owner.pages("/users", role="owner")) == 1
    # hand it back so the module's other tests keep their Owner: the new Owner signs in and hands over again
    b = app.browser()
    assert b.sign_in(nxt["email"], PW).status_code == 303
    new_owner = Rest(app.base, b.create_token("o", ALL_SCOPES))
    assert new_owner.ok(new_owner.patch(f"/users/{me['id']}", {"role": "owner"}))["role"] == "owner"
    assert len(owner.pages("/users", role="owner")) == 1


@case("S2", "D7.6.3 D8.1: the Owner's own role cannot be changed any other way (409 conflict)")
def test_owner_role_fixed(app):
    me = app.admin.ok(app.admin.get("/me"))
    problem_check(app.admin.patch(f"/users/{me['id']}", {"role": "admin"}), 409, "conflict")


@case("S2", "D8.1 D1.2: setting a password needs admin+, an email, and min length; it enables password sign-in; no hash is ever returned")
def test_set_password(app):
    a = app.admin
    u = mk_user(a, "viewer")
    assert u["has_password"] is False and "password" not in str(u).lower().replace("has_password", "")
    assert a.put(f"/users/{u['id']}/password", {"password": "short"}).status_code == 422
    assert a.put(f"/users/{u['id']}/password", {"password": PW}).status_code == 204
    assert a.ok(a.get(f"/users/{u['id']}"))["has_password"] is True
    assert app.browser().sign_in(u["email"], PW).status_code == 303
    noemail = a.ok(a.post("/users", {"name": "NoMail", "role": "viewer"}), 201)
    problem_check(a.put(f"/users/{noemail['id']}/password", {"password": PW}), 409, "conflict")
    problem_check(app.user("member").put(f"/users/{u['id']}/password", {"password": PW}), 403, "forbidden")


@case("S2", "D1.2: a User created without a password cannot sign in with one")
def test_no_password_no_sign_in(app):
    u = mk_user(app.admin, "viewer")
    assert app.browser().sign_in(u["email"], "anything at all 123").status_code == 401


@case("S2", "D1.5 D8.1: Service Accounts need admin+; exactly one of station_id/role; never role owner; name unique (409)")
def test_service_account_rules(app):
    a, m = app.admin, app.user("member")
    problem_check(m.post("/service_accounts", {"name": "nope", "role": "member"}), 403, "forbidden")
    field_error(a.post("/service_accounts", {"name": "neither"}), "/role")
    field_error(a.post("/service_accounts", {"name": "both", "role": "member", "station_id": str(uuid.uuid4())}), "/station_id")
    field_error(a.post("/service_accounts", {"name": "own", "role": "owner"}), "/role", "not_allowed")
    sa = a.ok(a.post("/service_accounts", {"name": "uniq-sa", "role": "member"}), 201)
    assert sa["kind"] == "service_account" and sa["role"] == "member" and sa["station_id"] is None
    problem_check(a.post("/service_accounts", {"name": "uniq-sa", "role": "viewer"}), 409, "conflict")
    assert sa["id"] in {x["id"] for x in a.pages("/service_accounts")}


@case("S5", "D1.5: a Station Worker is bound to a Station that must exist; several Workers may serve one Station")
def test_station_workers(app, floor):
    a = app.admin
    field_error(a.post("/service_accounts", {"name": "ghost", "station_id": str(uuid.uuid4())}), "/station_id", "invalid_reference")
    w1 = floor.add_worker("build")
    w2 = floor.add_worker("build")
    assert w1.get("/me").json()["station_id"] == w2.get("/me").json()["station_id"] == floor.stations["build"]
    assert len(a.pages("/service_accounts", station_id=floor.stations["build"])) >= 2
