import hashlib
import io
import tarfile
import uuid

import httpx
import pytest

from support.client import field_error, problem_check
from support.marks import case
from support.world import child, commit, make_floor, submit

S3 = True
APP_ENV = {"MATARA_FILE_MAX_BYTES": "65536"}
LAYOUT = {"top": (None, ["lead", "writer", "tester"])}


def sha(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def upload(rest, floor_id, content: bytes, media_type="text/plain", digest=None, key=None):
    headers = {"Content-Type": media_type} if media_type else {}
    return rest.send("PUT", f"/floors/{floor_id}/files/{digest or sha(content)}", content=content, key=key, headers=headers)


def download(rest, floor_id, digest, **headers):
    return rest.c.get(f"/floors/{floor_id}/files/{digest}/content",
                      headers={"Authorization": f"Bearer {rest.token}", "Accept": "*/*", **headers})


def bucket(app):
    return httpx.get(app.s3[2] + "/_admin/objects").json()


def refused(app):
    return httpx.get(app.s3[2] + "/_admin/refused").json()


@pytest.fixture
def fl(app):
    return make_floor(app, layout=LAYOUT)


def tgz(files, extra=()):
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w:gz", format=tarfile.GNU_FORMAT) as t:
        for path, content in files:
            info = tarfile.TarInfo(path)
            info.size, info.mode = len(content), 0o755 if path.endswith(".sh") else 0o644
            t.addfile(info, io.BytesIO(content))
        for info in extra:
            t.addfile(info)
    return out.getvalue()


def link(path, kind, target=""):
    info = tarfile.TarInfo(path)
    info.type, info.linkname = kind, target
    return info


def make_archive(fl, content):
    assert upload(fl.admin, fl.id, content, "application/gzip").status_code in (200, 201)
    return sha(content)


def make_skill(fl, name, files):
    archive = make_archive(fl, tgz(files))
    return fl.admin.ok(fl.admin.post("/skills", {"floor_revision_id": fl.rev_id, "name": name, "archive_sha256": archive}), 201)


def modes(content):
    with tarfile.open(fileobj=io.BytesIO(content), mode="r:gz") as t:
        return {m.name: m.mode for m in t.getmembers()}


@case("S10", "R-FILE D1: an upload streams to the bucket under its sha256, the same content again is the same File, and the hash is checked")
def test_upload_is_content_addressed(app, fl):
    a = app.admin
    content = b"# Plan\nstep one\n"
    first = a.ok(upload(a, fl.id, content, "text/markdown; charset=utf-8"), 201)
    assert first == {"kind": "file", "floor_id": fl.id, "sha256": sha(content), "size": len(content),
                     "media_type": "text/markdown; charset=utf-8", "created_at": first["created_at"]}
    held = {o["key"]: o for o in bucket(app)}
    assert held[f"sha256/{sha(content)}"]["sha256"] == sha(content)
    assert held[f"sha256/{sha(content)}"]["content_type"] == "text/markdown; charset=utf-8"
    again = a.ok(upload(a, fl.id, content, "application/octet-stream"), 200)
    assert again == first
    field_error(upload(a, fl.id, b"not the declared content", digest=sha(b"declared")), "sha256", "invalid_format")
    assert f"sha256/{sha(b'declared')}" not in {o["key"] for o in bucket(app)}
    problem_check(upload(a, fl.id, b"x" * 65537), 413, "payload_too_large")
    assert a.ok(upload(a, fl.id, b"y" * 65536), 201)["size"] == 65536
    assert a.ok(upload(a, fl.id, b"bare", media_type=None), 201)["media_type"] == "application/octet-stream"
    field_error(upload(a, fl.id, b"z", media_type="not a type"), "Content-Type", "invalid_format")
    problem_check(upload(a, fl.id, b"q", digest="ABC"), 404, "not_found")
    problem_check(upload(a, str(uuid.uuid4()), b"q"), 404, "not_found")
    assert refused(app) == []


@case("S10", "R-FILE R-IDEM: an upload needs an Idempotency-Key, and a repeat with the same key replays the first answer")
def test_upload_idempotency(app, fl):
    a = app.admin
    r = a.c.put(f"/floors/{fl.id}/files/{sha(b'k')}", content=b"k", headers={"Authorization": f"Bearer {a.token}"})
    problem_check(r, 400, "idempotency_key_required")
    key = str(uuid.uuid4())
    one = upload(a, fl.id, b"keyed", key=key)
    two = upload(a, fl.id, b"keyed", key=key)
    assert (one.status_code, two.status_code) == (201, 201)
    assert two.headers.get("idempotent-replayed") == "true" and two.json() == one.json()
    problem_check(upload(a, fl.id, b"other keyed", key=key), 422, "idempotency_key_reused")


@case("S10", "R-FILE R-AUTHZ D8: members and the Floor's Station Workers upload; a File is read by admins and by readers of a reference only")
def test_who_uploads_and_reads(app, fl):
    other = make_floor(app, layout=LAYOUT)
    viewer, member = app.user("viewer"), app.user("member")
    w = fl.workers["lead"]
    problem_check(upload(viewer, fl.id, b"v"), 403, "forbidden")
    assert member.ok(upload(member, fl.id, b"from a member"), 201)["floor_id"] == fl.id
    assert w.ok(upload(w, fl.id, b"from a worker"), 201)["floor_id"] == fl.id
    problem_check(upload(w, other.id, b"elsewhere"), 404, "not_found")
    digest = sha(b"from a worker")
    got = download(app.admin, fl.id, digest)
    assert got.status_code == 200 and got.content == b"from a worker"
    assert got.headers["content-type"] == "text/plain" and got.headers["etag"] == f'"{digest}"'
    assert got.headers["x-content-type-options"] == "nosniff" and got.headers["content-disposition"] == "attachment"
    assert download(app.admin, fl.id, digest, **{"If-None-Match": f'"{digest}"'}).status_code == 304
    assert app.admin.ok(app.admin.get(f"/floors/{fl.id}/files/{digest}"))["size"] == len(b"from a worker")
    for reader in (viewer, member, w, fl.workers["writer"]):
        problem_check(download(reader, fl.id, digest), 404, "not_found")
        problem_check(reader.get(f"/floors/{fl.id}/files/{digest}"), 404, "not_found")
    problem_check(download(app.admin, other.id, digest), 404, "not_found")


@case("S10", "R-SKILL D2 D8: Skills live on the Revision, a Station lists them by name, its Worker reads and downloads its own Station's Skills only")
def test_skills_are_read_by_their_station(app, fl):
    a = fl.admin
    archive = tgz([("SKILL.md", b"# Review\n"), ("scripts/check.sh", b"echo check\n")])
    review = make_skill(fl, "review", [("SKILL.md", b"# Review\n"), ("scripts/check.sh", b"echo check\n")])
    make_skill(fl, "write", [("SKILL.md", b"# Write\n")])
    assert review["archive"] == {"sha256": sha(archive), "size": len(archive), "media_type": "application/gzip"}
    assert "files" not in review
    field_error(a.patch(f"/stations/{fl.stations['tester']}", {"skills": ["review", "missing"]}), "/skills/1", "invalid_reference")
    assert a.ok(a.patch(f"/stations/{fl.stations['tester']}", {"skills": ["review"]}))["skills"] == ["review"]
    a.ok(a.patch(f"/stations/{fl.stations['writer']}", {"skills": ["write"]}))
    tester, writer = fl.workers["tester"], fl.workers["writer"]
    assert [k["name"] for k in tester.pages("/skills")] == ["review"]
    assert tester.ok(tester.get(f"/skills/{review['id']}"))["archive"] == review["archive"]
    problem_check(writer.get(f"/skills/{review['id']}"), 404, "not_found")
    assert [k["name"] for k in writer.pages("/skills")] == ["write"]
    assert [k["name"] for k in a.pages("/skills", floor_revision_id=fl.rev_id)] == ["review", "write"]
    problem_check(app.user("viewer").get("/skills"), 403, "forbidden")
    problem_check(app.user("member").get(f"/skills/{review['id']}"), 403, "forbidden")
    got = download(tester, fl.id, sha(archive))
    assert got.status_code == 200 and got.content == archive
    assert modes(got.content) == {"SKILL.md": 0o644, "scripts/check.sh": 0o755}
    problem_check(download(writer, fl.id, sha(archive)), 404, "not_found")
    assert writer.ok(writer.get(f"/stations/{fl.stations['tester']}"))["skills"] == ["review"]


@case("S10", "R-SKILL D2 D10: a Skill needs a valid name and a tar.gz File of its Floor with a top SKILL.md; names are unique")
def test_skill_validation(app, fl):
    a = fl.admin
    main = make_archive(fl, tgz([("SKILL.md", b"# Main\n")]))
    r = a.post("/skills", {"floor_revision_id": fl.rev_id, "name": "Bad_Name", "archive_sha256": "nope"})
    field_error(r, "/name", "invalid_format")
    field_error(r, "/archive_sha256", "invalid_format")
    new = lambda archive: a.post("/skills", {"floor_revision_id": fl.rev_id, "name": "x", "archive_sha256": archive})
    field_error(new(sha(b"never uploaded")), "/archive_sha256", "invalid_reference")
    field_error(new(make_archive(fl, b"# not an archive\n")), "/archive_sha256", "invalid_format")
    field_error(new(make_archive(fl, tgz([("x/SKILL.md", b"# Nested\n")]))), "/archive_sha256", "required")
    field_error(a.post("/skills", {"floor_revision_id": fl.rev_id, "name": "x", "files": []}), "/files", "unknown_field")
    ok = {"floor_revision_id": fl.rev_id, "name": "main", "archive_sha256": main}
    a.ok(a.post("/skills", ok), 201)
    problem_check(a.post("/skills", ok), 409, "conflict")
    problem_check(app.user("member").post("/skills", {**ok, "name": "other"}), 403, "forbidden")


UNSAFE = {
    "a path that escapes": [link("../evil", tarfile.REGTYPE)],
    "an absolute path": [link("/etc/evil", tarfile.REGTYPE)],
    "a symlink that escapes": [link("up", tarfile.SYMTYPE, "../..")],
    "a symlink with an absolute target": [link("etc", tarfile.SYMTYPE, "/etc")],
    "a hard link that escapes": [link("pw", tarfile.LNKTYPE, "../../etc/passwd")],
    "a path through a symlink": [link("d", tarfile.SYMTYPE, "."), link("d/x", tarfile.REGTYPE)],
    "a device file": [link("tty", tarfile.CHRTYPE)],
    "a FIFO": [link("pipe", tarfile.FIFOTYPE)],
}


@case("S10", "R-SKILL D2: Matara reads a Skill's archive and refuses paths and links that leave the folder, paths through a symlink, devices and FIFOs")
@pytest.mark.parametrize("why", list(UNSAFE))
def test_unsafe_archives_are_refused(app, fl, why):
    a = fl.admin
    archive = make_archive(fl, tgz([("SKILL.md", b"# Unsafe\n")], UNSAFE[why]))
    field_error(a.post("/skills", {"floor_revision_id": fl.rev_id, "name": "unsafe", "archive_sha256": archive}), "/archive_sha256", "invalid_format")
    good = make_skill(fl, "good", [("SKILL.md", b"# Good\n")])
    field_error(a.patch(f"/skills/{good['id']}", {"archive_sha256": archive}), "/archive_sha256", "invalid_format")
    assert a.ok(a.get(f"/skills/{good['id']}"))["archive"] == good["archive"]


@case("S10", "R-SKILL D2: symlinks and hard links that stay inside the Skill's folder are kept")
def test_inner_links_are_kept(app, fl):
    inner = [link("scripts/go", tarfile.SYMTYPE, "run.sh"), link("again.sh", tarfile.LNKTYPE, "scripts/run.sh")]
    archive = make_archive(fl, tgz([("SKILL.md", b"# Linked\n"), ("scripts/run.sh", b"echo run\n")], inner))
    a = fl.admin
    a.ok(a.post("/skills", {"floor_revision_id": fl.rev_id, "name": "linked", "archive_sha256": archive}), 201)


@case("S10", "R-SKILL D2: Skills freeze with the Revision, a used Skill cannot be deleted, and a fork copies Skills as references to the same File")
def test_skills_freeze_and_fork(app, fl):
    a = fl.admin
    review = make_skill(fl, "review", [("SKILL.md", b"# Review v1\n")])
    v2_archive = make_archive(fl, tgz([("SKILL.md", b"# Review v2\n")]))
    a.ok(a.patch(f"/stations/{fl.stations['tester']}", {"skills": ["review"]}))
    problem_check(a.delete(f"/skills/{review['id']}"), 409, "invalid_state")
    held = len(bucket(app))
    submit(app.user("member"), fl)
    v2 = {"archive_sha256": v2_archive}
    problem_check(a.patch(f"/skills/{review['id']}", v2), 409, "revision_frozen")
    problem_check(a.post("/skills", {"floor_revision_id": fl.rev_id, "name": "late", **v2}), 409, "revision_frozen")
    fork = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    copied = a.pages("/skills", floor_revision_id=fork["id"])
    assert [k["name"] for k in copied] == ["review"]
    assert copied[0]["id"] != review["id"] and copied[0]["archive"] == review["archive"]
    assert {s["name"]: s["skills"] for s in fork["stations"]}["tester"] == ["review"]
    assert len(bucket(app)) == held
    changed = a.ok(a.patch(f"/skills/{copied[0]['id']}", v2))
    assert changed["archive"]["sha256"] == v2_archive
    assert a.ok(a.get(f"/skills/{review['id']}"))["archive"] == review["archive"]


@case("S10", "R-FILEATT D3 D6: an Attachment is a url or a File, on create and on return; Attachments and History show the File's hash, size and media type")
def test_file_attachments(app, fl):
    member, viewer = app.user("member"), app.user("viewer")
    lead, writer = fl.workers["lead"], fl.workers["writer"]
    wo = submit(member, fl)
    brief = b"brief for the writer"
    lead.ok(upload(lead, fl.id, brief), 201)
    c = child(lead, fl, wo["id"], to="writer", attachments=[{"label": "Brief", "file_sha256": sha(brief)}])
    assert download(writer, fl.id, sha(brief)).content == brief
    writer.ok(writer.post(f"/work_items/{c['id']}/return", {"result": "written"}))
    lead.ok(lead.post(f"/work_items/{c['id']}/accept"))
    report = b"%PDF-1.7 the report"
    lead.ok(upload(lead, fl.id, report, "application/pdf"), 201)
    other = make_floor(app, layout=LAYOUT)
    app.admin.ok(upload(app.admin, other.id, b"foreign"), 201)
    ret = lambda atts: lead.post(f"/work_items/{wo['id']}/return", {"result": "done", "attachments": atts})
    field_error(ret([{"label": "both", "url": "https://example.com/x", "file_sha256": sha(report)}]), "/attachments/0", "required")
    field_error(ret([{"label": "neither"}]), "/attachments/0", "required")
    field_error(ret([{"label": "foreign", "file_sha256": sha(b"foreign")}]), "/attachments/0/file_sha256", "invalid_reference")
    lead.ok(ret([{"label": "Report", "file_sha256": sha(report)}, {"label": "PR", "url": "https://example.com/pr/1"}]))
    atts = viewer.pages("/attachments", work_item_id=wo["id"])
    assert atts[0]["label"] == "Report" and atts[0]["url"] is None
    assert atts[0]["file"] == {"floor_id": fl.id, "sha256": sha(report), "size": len(report), "media_type": "application/pdf"}
    assert atts[1]["url"] == "https://example.com/pr/1" and atts[1]["file"] is None
    events = app.admin.pages(f"/work_orders/{wo['id']}/history")
    returned = [e for e in events if e["kind"] == "returned" and e["work_item_id"] == wo["id"]][0]
    assert returned["detail"]["attachments"][0]["file"] == {"sha256": sha(report), "size": len(report), "media_type": "application/pdf"}
    created = [e for e in events if e["kind"] == "created"][0]
    assert created["detail"]["attachments"][0]["file"]["sha256"] == sha(brief)
    got = download(viewer, fl.id, sha(report))
    assert got.status_code == 200 and got.content == report and got.headers["content-type"] == "application/pdf"
    problem_check(download(fl.workers["tester"], fl.id, sha(report)), 404, "not_found")


@case("S10", "R-FILEATT D3 D6 D8: a Work Order is submitted with Attachments (the same shape as a child's); the root Station's Worker reads its Files, a Station that cannot see the item gets 404, and the submitted History shows them")
def test_work_order_inputs(app, fl):
    member, viewer = app.user("member"), app.user("viewer")
    lead, writer = fl.workers["lead"], fl.workers["writer"]
    spec, data = b"# the spec\n", b"a,b\n1,2\n"
    assert member.ok(upload(member, fl.id, spec, "text/markdown"), 201)["size"] == len(spec)
    member.ok(upload(member, fl.id, data, "text/csv"), 201)
    other = make_floor(app, layout=LAYOUT)
    app.admin.ok(upload(app.admin, other.id, b"foreign"), 201)
    send = lambda atts: member.post("/work_orders", {"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "1000000000", "attachments": atts})
    field_error(send([{"label": "both", "url": "https://example.com/x", "file_sha256": sha(spec)}]), "/attachments/0", "required")
    field_error(send([{"label": "neither"}]), "/attachments/0", "required")
    field_error(send([{"label": "ok", "url": "https://example.com/x"}, {"label": "bad", "file_sha256": "xyz"}]), "/attachments/1/file_sha256", "invalid_format")
    field_error(send([{"label": "unknown", "file_sha256": sha(b"never uploaded")}]), "/attachments/0/file_sha256", "invalid_reference")
    field_error(send([{"label": "foreign", "file_sha256": sha(b"foreign")}]), "/attachments/0/file_sha256", "invalid_reference")
    assert not [w for w in app.admin.pages("/work_orders") if w["title"] == "T"]
    wo =member.ok(send([{"label": "Spec", "file_sha256": sha(spec)}, {"label": "Data", "file_sha256": sha(data)},
                         {"label": "Docs", "url": "https://example.com/docs"}]), 201)
    atts = viewer.pages("/attachments", work_item_id=wo["id"])
    assert [a["label"] for a in atts] == ["Spec", "Data", "Docs"]
    assert atts[0]["file"] == {"floor_id": fl.id, "sha256": sha(spec), "size": len(spec), "media_type": "text/markdown"}
    assert atts[2]["url"] == "https://example.com/docs" and atts[2]["file"] is None
    submitted = [e for e in app.admin.pages(f"/work_orders/{wo['id']}/history") if e["kind"] == "submitted"][0]
    assert submitted["detail"]["attachment_count"] == 3
    assert submitted["detail"]["attachments"][1]["file"] == {"sha256": sha(data), "size": len(data), "media_type": "text/csv"}
    got = download(lead, fl.id, sha(spec))
    assert got.status_code == 200 and got.content == spec
    assert lead.ok(lead.get(f"/floors/{fl.id}/files/{sha(spec)}"))["media_type"] == "text/markdown"
    problem_check(download(writer, fl.id, sha(spec)), 404, "not_found")
    problem_check(writer.get(f"/floors/{fl.id}/files/{sha(spec)}"), 404, "not_found")
    commit(fl, wo)
    child(lead, fl, wo["id"], to="writer", attachments=[{"label": "Data", "file_sha256": sha(data)}])
    problem_check(download(writer, fl.id, sha(spec)), 404, "not_found")
    assert download(writer, fl.id, sha(data)).content == data


@case("S10", "R-DOCS R-FILE R-SKILL: the OpenAPI document describes the File and Skill operations")
def test_documents_describe_files_and_skills(app):
    doc = httpx.get(app.base + "/rest/v1/openapi.json").json()
    ops = {op["operationId"] for p in doc["paths"].values() for op in p.values() if isinstance(op, dict) and "operationId" in op}
    assert {"uploadFile", "getFile", "getFileContent", "listSkills", "createSkill", "getSkill", "updateSkill", "deleteSkill"} <= ops
    assert "/floors/{floor_id}/files/{sha256}" in doc["paths"]
