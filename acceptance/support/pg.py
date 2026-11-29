"""Throwaway Postgres cluster (initdb/pg_ctl on a unix socket), as in ADR-0012. Used only to start/stop/restart it
and to give Matara a DATABASE_URL; the suite never reads Matara's tables."""
import os
import shutil
import subprocess
import tempfile
from pathlib import Path


def pg_bin() -> Path:
    if os.environ.get("PG_BIN"):
        return Path(os.environ["PG_BIN"])
    found = shutil.which("initdb")
    if found:
        return Path(found).resolve().parent
    out = subprocess.run(["mise", "where", "postgres"], capture_output=True, text=True)
    if out.returncode == 0:
        return Path(out.stdout.strip()) / "bin"
    raise RuntimeError("initdb not found: set PG_BIN or install postgres with mise")


class Postgres:
    def __init__(self):
        self.dir = Path(tempfile.mkdtemp(prefix="matara-acc-pg."))
        self.bin = pg_bin()
        self.n = 0

    def _run(self, *a, **kw):
        return subprocess.run([str(self.bin / a[0]), *a[1:]], check=True, capture_output=True, text=True, **kw)

    def start(self):
        if not (self.dir / "data").exists():
            self._run("initdb", "-D", str(self.dir / "data"), "-U", "postgres", "-A", "trust", "--no-sync", "-E", "UTF8")
        self._ctl("start")
        return self

    def _ctl(self, verb, mode="fast"):
        opts = f"-c listen_addresses= -c unix_socket_directories={self.dir} -c fsync=off -c port=5432"
        args = ["pg_ctl", "-D", str(self.dir / "data"), "-w", "-l", str(self.dir / "pg.log")]
        if verb != "start":
            args += ["-m", mode]
        else:
            args += ["-o", opts]
        self._run(*args, verb)

    def stop(self, mode="fast"):
        self._ctl("stop", mode)

    def restart(self):
        self.stop()
        self.start()

    def destroy(self):
        try:
            self.stop("immediate")
        except Exception:
            pass
        shutil.rmtree(self.dir, ignore_errors=True)

    def create_db(self) -> str:
        self.n += 1
        name = f"acc_{os.getpid()}_{self.n}"
        self._run("psql", "-h", str(self.dir), "-U", "postgres", "-d", "postgres", "-c", f'CREATE DATABASE "{name}"')
        return f"postgres://postgres@localhost/{name}?host={self.dir}"
