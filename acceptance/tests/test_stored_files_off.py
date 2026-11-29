import hashlib

import httpx
import pytest

from support.client import field_error, problem_check
from support.marks import case
from support.world import make_floor

LAYOUT = {"top": (None, ["lead"])}


@case("S10", "R-STORAGE R-CONFIG: without storage Matara starts and is ready, and the File endpoints answer 503")
def test_file_endpoints_without_storage(app):
    assert httpx.get(app.base + "/readyz").status_code == 200
    fl = make_floor(app, layout=LAYOUT)
    a = app.admin
    digest = hashlib.sha256(b"x").hexdigest()
    problem_check(a.send("PUT", f"/floors/{fl.id}/files/{digest}", content=b"x"), 503, "unavailable")
    r = a.c.get(f"/floors/{fl.id}/files/{digest}/content", headers={"Authorization": f"Bearer {a.token}"})
    problem_check(r, 503, "unavailable")
    body = {"floor_revision_id": fl.rev_id, "name": "x", "archive_sha256": digest}
    field_error(a.post("/skills", body), "/archive_sha256", "invalid_reference")
    assert a.ok(a.get("/skills", floor_revision_id=fl.rev_id))["data"] == []


@case("S10", "R-STORAGE R-CONFIG: storage settings come all together; a partial set stops boot naming the missing variable, never the secret")
@pytest.mark.parametrize("drop", ["MATARA_STORAGE_ENDPOINT", "MATARA_STORAGE_BUCKET", "MATARA_STORAGE_ACCESS_KEY_ID", "MATARA_STORAGE_SECRET_ACCESS_KEY"])
def test_partial_storage_refused(boot, drop):
    env = {"MATARA_STORAGE_ENDPOINT": "http://127.0.0.1:9", "MATARA_STORAGE_BUCKET": "matara-x",
           "MATARA_STORAGE_ACCESS_KEY_ID": "GKx", "MATARA_STORAGE_SECRET_ACCESS_KEY": "do-not-print-me"}
    env.pop(drop)
    m = boot(env)
    assert m.exit_code() != 0
    out = m.output()
    assert drop in out and "do-not-print-me" not in out
