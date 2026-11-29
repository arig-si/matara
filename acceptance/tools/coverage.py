"""Coverage table generator/checker: scans @case(slice, req) decorators.
   python tools/coverage.py          -> Markdown table on stdout
   python tools/coverage.py --check  -> exit 1 if a requirement or domain.md section has no test"""
import ast
import re
import sys
from collections import defaultdict
from pathlib import Path

R = {
 "R-ERR": "One error format for every error, malformed requests and unknown routes included",
 "R-PAGE": "Every collection cursor-paginated with a total order",
 "R-IDEM": "Every write needs an Idempotency Key and takes effect once per key, except a Floor's heartbeat (a fact of now)",
 "R-NOCOOKIE": "REST refuses cookies/Sessions",
 "R-SSE": "SSE: every History Event after a cursor exactly once in seq order, also after reconnect",
 "R-WS": "WebSocket: same guarantee, also after reconnect; Q-1 upgrade authentication",
 "R-PW": "Password strategy turned on by configuration alone",
 "R-OIDC": "OIDC turned on by configuration alone, alone or together with password",
 "R-KEY": "(iss, sub) keying, no email linking",
 "R-JWKS": "Strict iss/aud, JWKS cache with key rotation",
 "R-REFRESH": "Refresh re-validates with the provider",
 "R-LOGOUT": "RP-initiated logout",
 "R-TOKENS": "Scoped, revocable tokens",
 "R-OWNER": "First Owner from configuration",
 "R-AUTHZ": "Authorization per §8 incl. Station Workers and System Actor (Q-3 Service Account submitter)",
 "R-PAGES": "Pages: sign-in/out, OIDC, link identity, personal API token, error pages, wrong-place page",
 "R-CONFIG": "Config from environment",
 "R-MIGRATE": "Migrations on boot",
 "R-DURABLE": "Data survives restart of Matara and of Postgres",
 "R-HEALTH": "/healthz and /readyz semantics",
 "R-DOCS": "Valid OpenAPI 3.1 and AsyncAPI documents served",
 "R-STATION": "Station title, job, prompt and profiles on the Floor Revision; a Station Worker reads only its own prompt",
 "R-PROFILE": "A profile on each Work Item: the recommended default, an unknown name refused, changed by the customer",
 "R-QUESTION": "Questions asked by a supplier, answered once by the Actor asked, closed unanswered on accept, in History",
 "R-STORAGE": "Storage from environment; without it Matara starts and the File endpoints answer 503",
 "R-FILE": "Content-addressed Files uploaded and downloaded through Matara, idempotent, size-limited, read only through a reference",
 "R-SKILL": "Skills on the Floor Revision: frozen, copied by reference on fork, read by the Station that uses them",
 "R-CURSOR": "A Work Item's cursor moved forward by compare-and-set by its supplying Station, each move in History",
 "R-REPOSITORY": "Repositories of a Work Order created by a supplying Station, unique by name, read by whoever reads the Work Order",
 "R-FILEATT": "An Attachment is a url or a File, on submit, create and on return; the API and History show hash, size and media type",
 "R-HANDOFF": "Handoff: the supplier commits to or pushes back on a Work Item before work, within handoff_rounds; the customer amends; nothing queues",
 "R-HARNESS": "A profile's harness_settings: an object opaque to Matara, read by the runner's adapter for that harness",
 "R-LOADONSTART": "load_on_start on the Floor Revision: skill names each session loads first, not checked against Skills, copied by a fork",
 "R-RUN": "The run record of a Work Item: wanted worked out by Matara, actual reported by the supplying Station, each change in History, neither enforced",
}
D = {f"D{i}": t for i, t in enumerate(["Entities", "Floors and Revisions", "Work Item state machine", "Spent and Budget", "Work Order fields",
                                       "History", "Identity and authentication", "Authorization", "Streams", "Text limits"], 1)}


def scan(root: Path):
    out = []
    for f in sorted((root / "tests").glob("test_*.py")):
        if f.name == "test_selftest.py":
            continue
        for n in ast.walk(ast.parse(f.read_text())):
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)):
                for d in n.decorator_list:
                    if isinstance(d, ast.Call) and getattr(d.func, "id", "") == "case":
                        sl, rq = (a.value for a in d.args)
                        out.append((f.name, n.name, sl, rq))
    return out


def main():
    cases = scan(Path(__file__).resolve().parent.parent)
    by = defaultdict(list)
    for f, name, sl, rq in cases:
        for tag in set(re.findall(r"\bR-[A-Z]+\b", rq)):
            by[tag].append((f, name, sl))
        for tag in set(re.findall(r"\bD(\d{1,2})(?:\.\d+)*\b", rq)):
            by["D" + tag].append((f, name, sl))
    missing = [t for t in [*R, *D] if t not in by]
    unknown = [t for t in by if t not in R and t not in D]
    if "--check" in sys.argv:
        print(f"{len(cases)} tests; missing: {missing}; unknown tags: {unknown}")
        sys.exit(1 if missing or unknown else 0)

    def row(tag, title):
        t = by.get(tag, [])
        slices = ", ".join(sorted({s for *_, s in t}))
        files = sorted({f.removeprefix("test_").removesuffix(".py") for f, *_ in t})
        return f"| {tag} | {title} | {len(t)} | {slices} | {', '.join(files)} |"
    print("| Tag | Requirement | Tests | Slices | Files (tests/test_<name>.py) |\n|---|---|---|---|---|")
    for tag, title in R.items():
        print(row(tag, title))
    for tag, title in D.items():
        print(row(tag, "domain.md §" + tag[1:] + " " + title))
    print(f"\n{len(cases)} tests in total.")


main()
