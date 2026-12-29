"""Exercise the development command from independent, disposable workspaces."""
from contextlib import contextmanager
from hashlib import sha256
from http.client import HTTPConnection
from pathlib import Path
import json
import select
import socket
import subprocess
import tempfile
import unittest

COMPILER = Path(__file__).resolve().parents[2]
LAUNCHER = COMPILER / "bin/ternlo-http-dev"
EXAMPLE = COMPILER.parent / "examples/http-dev"
IP = "127.0.0.1"


def workspace(parent, name, *, change=None, grants=()):
    root = parent / name
    (root / "src").mkdir(parents=True)
    manifest = json.loads((EXAMPLE / "ternlo.json").read_text())
    manifest.update(name=name, capabilities=grants)
    (root / "ternlo.json").write_text(json.dumps(manifest))
    source = (EXAMPLE / "src/app.ternlo").read_text()
    if change:
        assert change[0] in source
        source = source.replace(*change)
    (root / "src/app.ternlo").write_text(source)
    # Only approve the synthetic inputs constructed in this temporary directory.
    def pkg(*args):
        subprocess.run([COMPILER / "bin/ternlo", "pkg", *args], check=True,
                       stdout=subprocess.DEVNULL, timeout=30)

    pkg("resolve", root)
    pkg("approve", root, sha256((root / "ternlo.lock").read_bytes()).hexdigest())
    return root


@contextmanager
def running(root, port=0, *, eof=False):
    child = subprocess.Popen([LAUNCHER, ".", str(port)], cwd=root, stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        assert select.select([child.stdout], [], [], 15)[0], "startup timeout"
        line = child.stdout.readline()
        assert line.startswith(b"http://127.0.0.1:"), line
        bound = int(line.split(b":")[-1])
        assert not port or bound == port
        yield bound
    finally:
        try:
            if eof:
                child.stdin.close()
            else:
                # Keep stdin open until exit to prove that stop works without EOF.
                child.stdin.write(b"stop\n")
                child.stdin.flush()
            assert child.wait(timeout=5) == 0, child.stdout.read()
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
            child.stdin.close()
            child.stdout.close()


class DevelopmentHost(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="http workspaces ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def refused(self, root, reason, port=0):
        run = subprocess.run([LAUNCHER, ".", str(port)], cwd=root, input=b"",
                             capture_output=True, timeout=15)
        self.assertNotEqual(run.returncode, 0)
        self.assertNotIn(b"http://127.0.0.1:", run.stdout)
        self.assertIn(reason, run.stderr)

    def test_independent_workspaces_and_rebind(self):
        first = workspace(self.root, "first")
        second = workspace(self.root, "second", change=('"hello"', '"other"'))
        port = 0
        for root, body in [(first, b"hello"), (second, b"other"), (first, b"hello")]:
            with running(root, port) as port:
                conn = HTTPConnection(IP, port, timeout=4)
                try:
                    conn.request("GET", "/")
                    reply = conn.getresponse()
                    self.assertEqual(reply.status, 200)
                    self.assertEqual(reply.getheader("Content-Type"), "text/plain; charset=utf-8")
                    self.assertEqual(reply.read(), body)
                finally:
                    conn.close()

    def test_response_limit_and_eof(self):
        for size, status in [(4096, 200), (4097, 500)]:
            text = "x" * size
            root = workspace(self.root, "body" + str(size), change=('"hello"', json.dumps(text)))
            with running(root, eof=True) as port:
                conn = HTTPConnection(IP, port, timeout=4)
                try:
                    conn.request("GET", "/", headers={"Accept": "text/plain", "User-Agent": "demo"})
                    reply = conn.getresponse()
                    self.assertEqual(reply.status, status)
                    self.assertEqual(reply.read(), text.encode() if status == 200 else b"")
                finally:
                    conn.close()

    def test_reject_before_startup(self):
        root = workspace(self.root, "sample")
        with socket.socket() as occupied:
            occupied.bind((IP, 0))
            occupied.listen()
            self.refused(root, b"eaddrinuse", occupied.getsockname()[1])
        receipt = root / "ternlo.approved"
        receipt.rename(root / "held")
        self.refused(root, b"review and approve lock")
        (root / "held").rename(receipt)
        with (root / "src/app.ternlo").open("a") as src:
            src.write("\n")
        self.refused(root, b"lock mismatch")
        wrong = workspace(self.root, "wrong", change=("fn handle(", "fn different("))
        self.refused(wrong, b"handler contract")
        extra = workspace(self.root, "extra", grants=["output"])
        self.refused(extra, b"zero capabilities")


if __name__ == "__main__":
    unittest.main()
