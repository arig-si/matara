"""Test data builders that use only the REST API."""
import uuid

from support.client import Rest

LAYOUT = {  # group name -> (parent group name or None for the top group, [stations]); the first station is the Root
    "top": (None, ["manager"]),
    "impl": ("top", ["impl-manager", "build", "review"]),
    "plan": ("top", ["plan-manager", "research"]),
}


class Floor:
    def __init__(self, app, admin: Rest, floor, rev):
        self.app, self.admin, self.floor, self.rev = app, admin, floor, rev
        self.id, self.rev_id = floor["id"], rev["id"]
        self.stations: dict[str, str] = {}
        self.groups: dict[str, str] = {"top": rev["top_group_id"]}
        self.workers: dict[str, Rest] = {}
        self.worker_ids: dict[str, str] = {}

    def add_worker(self, station: str, scopes=("read", "work")) -> Rest:
        a = self.admin
        sa = a.ok(a.post("/service_accounts", {"name": f"w-{station}-{uuid.uuid4().hex[:8]}", "station_id": self.stations[station]}), 201)
        tok = a.ok(a.post(f"/service_accounts/{sa['id']}/api_tokens", {"name": "t", "scopes": list(scopes)}), 201)
        w = Rest(self.app.base, tok["secret"], station)
        self.workers[station] = w
        self.worker_ids[station] = sa["id"]
        return w


def make_floor(app, workers=True, layout=LAYOUT) -> Floor:
    """A Floor on its default Revision, with a Worker for every Station unless `workers` is false."""
    a = app.admin
    name = "f-" + uuid.uuid4().hex[:10]
    f = a.ok(a.post("/floors", {"name": name, "top_group_name": "top"}), 201)
    rev = a.ok(a.get(f"/floor_revisions/{f['default_revision_id']}"))
    fl = Floor(app, a, f, rev)
    for g, (parent, stations) in layout.items():
        if parent is not None:
            gr = a.ok(a.post("/station_groups", {"name": g, "parent_group_id": fl.groups[parent]}), 201)
            fl.groups[g] = gr["id"]
        for s in stations:
            fl.stations[s] = a.ok(a.post("/stations", {"name": s, "group_id": fl.groups[g]}), 201)["id"]
    if workers:
        for s in fl.stations:
            fl.add_worker(s)
    return fl


def commit(fl: Floor, item: dict, understanding="Understood") -> dict:
    """The supplying Station's Worker commits to an item `in_handoff`; anything else is returned as it is."""
    names = {v: k for k, v in fl.stations.items()}
    w = fl.workers.get(names.get(item["supplying_station_id"], ""))
    if item["state"] != "in_handoff" or w is None:
        return item
    return w.ok(w.post(f"/work_items/{item['id']}/commit", {"understanding": understanding}))


def submit(member: Rest, fl: Floor, budget="1000000000", handoff=False, **kw) -> dict:
    """Submit a Work Order; its supplier commits to it unless `handoff` keeps it in handoff."""
    body = {"floor_id": fl.id, "title": "Do it", "request": "Please", "budget_nano": budget, **kw}
    wo = member.ok(member.post("/work_orders", body), 201)
    return wo if handoff else commit(fl, wo)


def child(worker: Rest, fl: Floor, parent_id: str, to="impl-manager", budget="500000000", handoff=False, **kw) -> dict:
    """Create a child; its supplier commits to it unless `handoff` keeps it in handoff."""
    body = {"parent_id": parent_id, "supplying_station_id": fl.stations[to], "title": "Sub", "request": "Do part", "budget_nano": budget, **kw}
    c = worker.ok(worker.post("/work_items", body), 201)
    return c if handoff else commit(fl, c)
