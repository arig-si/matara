"""Start the built Matara binary with a given environment, on a free port."""
import os
import signal
import socket
import subprocess
import tempfile
import time
from pathlib import Path

import httpx

DEFAULT_BIN = "/floor/order/target/debug/matara"
SECRET_KEY = "c2VjcmV0LWtleS1mb3ItYWNjZXB0YW5jZS10ZXN0cy0zMi1ieXRlcyE="  # 40 bytes of base64


def matara_bin() -> str:
    return os.environ.get("MATARA_BIN") or os.path.join(os.environ.get("CARGO_TARGET_DIR", "/floor/order/target"), "debug", "matara")


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Matara:
    """One running (or failed-to-boot) Matara process."""

    def __init__(self, database_url: str, env: dict | None = None):
        self.port = free_port()
        self.base = f"http://127.0.0.1:{self.port}"
        self.env = {"MATARA_BASE_URL": self.base, "MATARA_LISTEN": f"127.0.0.1:{self.port}", "DATABASE_URL": database_url,
                    "MATARA_SECRET_KEY": SECRET_KEY, "MATARA_LOG": "info", **(env or {})}
        self.env = {k: v for k, v in self.env.items() if v is not None}
        self.log = Path(tempfile.mkdtemp(prefix="matara-acc-log.")) / "matara.log"
        self.proc: subprocess.Popen | None = None

    def start(self, wait: bool = True, timeout: float = 30):
        full = {"PATH": os.environ.get("PATH", ""), "HOME": os.environ.get("HOME", "/tmp"), **self.env}
        self.proc = subprocess.Popen([matara_bin(), "serve"], env=full, stdout=open(self.log, "ab"), stderr=subprocess.STDOUT)
        if wait:
            self.wait_healthy(timeout)
        return self

    def wait_healthy(self, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            if self.proc.poll() is not None:
                raise RuntimeError(f"matara exited with {self.proc.returncode}:\n{self.output()}")
            try:
                if httpx.get(self.base + "/healthz", timeout=1).status_code == 200:
                    return
            except httpx.HTTPError:
                pass
            time.sleep(0.1)
        raise TimeoutError(f"matara not healthy:\n{self.output()}")

    def wait_ready(self, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            try:
                if httpx.get(self.base + "/readyz", timeout=2).status_code == 200:
                    return
            except httpx.HTTPError:
                pass
            time.sleep(0.2)
        raise TimeoutError(f"matara not ready:\n{self.output()}")

    def exit_code(self, timeout=15) -> int:
        """For boots that are expected to fail: wait for the process to exit and return its code."""
        return self.proc.wait(timeout=timeout)

    def output(self) -> str:
        return self.log.read_text(errors="replace") if self.log.exists() else ""

    def stop(self, sig=signal.SIGTERM):
        if self.proc and self.proc.poll() is None:
            self.proc.send_signal(sig)
            try:
                self.proc.wait(timeout=20)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait()

    def restart(self):
        self.stop()
        self.start()
        self.wait_ready()
