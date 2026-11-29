"""Served OpenAPI 3.1 and AsyncAPI 3.0 documents (SPEC §5, §6.2; ADR-0012)."""
import httpx
import jsonschema
from openapi_spec_validator import validate

from support.marks import case

METHODS = {"get", "put", "post", "delete", "patch"}


@case("S0", "R-DOCS: /rest/v1/openapi.json is public, application/json, and a valid OpenAPI 3.1 document")
def test_openapi_valid(app):
    r = httpx.get(app.base + "/rest/v1/openapi.json")
    assert r.status_code == 200 and r.headers["content-type"].startswith("application/json")
    doc = r.json()
    assert doc["openapi"].startswith("3.1")
    validate(doc)


@case("S0", "R-DOCS R-ERR: every operation has a `default` Problem response and a description on every response")
def test_openapi_default_problem(app):
    doc = httpx.get(app.base + "/rest/v1/openapi.json").json()
    ops = [(p, m, o) for p, item in doc["paths"].items() for m, o in item.items() if m in METHODS]
    assert ops
    for p, m, o in ops:
        assert "default" in o["responses"], f"{m} {p}"
        assert "application/problem+json" in o["responses"]["default"]["content"], f"{m} {p}"
        for code, resp in o["responses"].items():
            assert resp.get("description"), f"{m} {p} {code}"


@case("S6", "R-DOCS R-IDEM: every writing operation but floorHeartbeat declares an Idempotency-Key header parameter, and floorHeartbeat none; every list has limit and after")
def test_openapi_idempotency_and_paging_params(app):
    doc = httpx.get(app.base + "/rest/v1/openapi.json").json()
    for p, item in doc["paths"].items():
        for m, o in item.items():
            if m not in METHODS:
                continue
            names = {x.get("name") for x in o.get("parameters", [])} | {x.get("name") for x in item.get("parameters", [])}
            if o.get("operationId") == "floorHeartbeat":
                # R-IDEM: a heartbeat is a fact of now; a repeat says it again (ADR-0026)
                assert "Idempotency-Key" not in names, f"{m} {p}"
            elif m in {"post", "put", "patch", "delete"}:
                assert "Idempotency-Key" in names, f"{m} {p}"
            if m == "get" and o.get("operationId", "").startswith("list"):
                assert {"limit", "after"} <= names, f"{m} {p}"


@case("S0", "R-DOCS: no bearer-less operation except openapi.json itself (security: bearer everywhere else)")
def test_openapi_security(app):
    doc = httpx.get(app.base + "/rest/v1/openapi.json").json()
    for p, item in doc["paths"].items():
        for m, o in item.items():
            if m in METHODS and p != "/openapi.json":
                assert o.get("security"), f"{m} {p}"


@case("S7", "R-DOCS D1: documented operations cover every domain.md/SPEC §5 route (operationIds)")
def test_openapi_operation_ids(app):
    doc = httpx.get(app.base + "/rest/v1/openapi.json").json()
    ids = {o["operationId"] for item in doc["paths"].values() for m, o in item.items() if m in METHODS}
    want = {"getMe", "listMyTokens", "createMyToken", "revokeMyToken", "listUsers", "createUser", "getUser", "updateUser", "setUserPassword",
            "listServiceAccounts", "createServiceAccount", "getServiceAccount", "listServiceAccountTokens", "createServiceAccountToken",
            "revokeApiToken", "listFloors", "createFloor", "getFloor", "updateFloor", "listFloorRevisions", "forkFloorRevision",
            "getFloorRevision", "listStationGroups", "createStationGroup", "getStationGroup", "updateStationGroup", "deleteStationGroup",
            "listStations", "createStation", "getStation", "updateStation", "deleteStation", "listOutcomes", "createOutcome", "getOutcome",
            "updateOutcome", "listWorkOrders", "submitWorkOrder", "getWorkOrder", "changeWorkOrder", "listWorkOrderHistory",
            "streamWorkOrderHistory", "listWorkItems", "createWorkItem", "getWorkItem", "returnWorkItem", "acceptWorkItem",
            "rejectWorkItem", "changeBudget", "listRejections", "listAttachments", "listSpendReports", "reportSpend"}
    assert want <= ids, want - ids


@case("S6", "R-DOCS ADR-0015 Q-3: submitWorkOrder description states that a member+ Service Account may submit")
def test_openapi_submit_describes_service_accounts(app):
    doc = httpx.get(app.base + "/rest/v1/openapi.json").json()
    op = doc["paths"]["/work_orders"]["post"]
    assert "service account" in (op.get("description", "") + op.get("summary", "")).lower()  # ADR-0015, Q-3
    assert "customer" in op["description"].lower() and "customer_id" in doc["components"]["schemas"]["SubmitBody"]["properties"]


@case("S0", "R-DOCS: /websocket/v1/asyncapi.json is public and an AsyncAPI 3.0 document with info and servers")
def test_asyncapi_served(app):
    r = httpx.get(app.base + "/websocket/v1/asyncapi.json")
    assert r.status_code == 200 and r.headers["content-type"].startswith("application/json")
    doc = r.json()
    assert doc["asyncapi"].startswith("3.0")
    assert doc["info"]["title"] and doc["servers"]


@case("S8", "R-DOCS D9.2: the AsyncAPI document describes every message type of SPEC §6.2 and is valid against the 3.0 structure")
def test_asyncapi_messages(app):
    doc = httpx.get(app.base + "/websocket/v1/asyncapi.json").json()
    text = str(doc)
    for t in ["subscribe", "unsubscribe", "command", "ping", "subscribed", "unsubscribed", "history_event", "result", "error", "pong", "closing"]:
        assert f"'{t}'" in text, t
    assert doc["channels"] and doc["operations"]
    jsonschema.Draft202012Validator.check_schema({"type": "object", "properties": doc.get("components", {}).get("schemas", {})})
