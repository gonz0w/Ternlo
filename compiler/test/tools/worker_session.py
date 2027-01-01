"""Real child VM reuse, exit, failure and parity checks on macOS and Linux."""
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


def children(parent):
    rows = subprocess.check_output(["ps", "-axww", "-o", "ppid=,pid=,args="], text=True)
    processes = [parts for row in rows.splitlines() if len(parts := row.split(None, 2)) == 3]
    owners = {parent}
    owners.update(int(pid) for ppid, pid, args in processes
                  if int(ppid) == parent and "erl_child_setup" in args)
    return [int(pid) for ppid, pid, args in processes
            if int(ppid) in owners and "compile.escript" in args]


class Worker(unittest.TestCase):
    def test_session(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            tool = root / "compiler"
            for name in ("lib", "priv", "src", "bin"):
                shutil.copytree(ROOT / name, tool / name)
            shutil.copy(ROOT / "mix.exs", tool)
            fast = tool / "bin/ternlo-fast"
            src = root / "input.ternlo"
            good = "module demo\npub pure fn value() -> Int { 1 }\n"
            src.write_text(good)
            args = ["--out", "out", src.name]
            env = os.environ.copy()
            for key in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT"):
                env.pop(key, None)

            def run(*argv):
                subprocess.run([fast, *argv], cwd=root, env=env, capture_output=True,
                               timeout=60, check=True)

            def files():
                return {p.name: p.read_bytes() for p in (root / "out").iterdir()}

            run("prepare")
            run("build", *args)
            expected = files()
            shutil.rmtree(root / "out")
            script = tool / "priv/compile.escript"
            original = script.read_text()
            for mode in ("quit", "reject", "stale", "eof", "limit", "atoms", "timeout"):
                if mode in ("limit", "atoms", "timeout"):
                    # Lower one guard in a disposable copy and force a deterministic failure.
                    old, new = {"limit": ("Count < 100", "Count < 1"),
                                "atoms": ("atom_count) < 65536", "atom_count) < 1"),
                                "timeout": ("after 25000", "after 1")}[mode]
                    self.assertIn(old, original)
                    modified = original.replace(old, new)
                    if mode == "timeout":
                        modified = modified.replace("Forms = symbols(binary_to_term(Data)),",
                                                    "timer:sleep(100), Forms = symbols(binary_to_term(Data)),")
                    script.write_text(modified)
                    run("prepare")
                    result = subprocess.run([fast, "worker-session", *args], cwd=root, env=env,
                                            input=b"build\nbuild\n", capture_output=True, timeout=45)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(result.stdout.count(b"ok\n"), int(mode == "limit"))
                    self.assertNotIn(b"Last message", result.stderr)
                    continue
                src.write_text(good)
                with subprocess.Popen([fast, "worker-session", *args], cwd=root, env=env,
                                      stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE) as p:
                    def reply(request=None, want=b"ok\n"):
                        if request:
                            p.stdin.write(request)
                            p.stdin.flush()
                        self.assertTrue(select.select([p.stdout], [], [], 45)[0])
                        self.assertEqual(p.stdout.readline(), want)

                    try:
                        reply(want=b"ready\n")
                        reply(b"build\n")
                        self.assertEqual(files(), expected)
                        pid, = children(p.pid)
                        if mode == "quit":
                            src.write_text(good.replace("1", "2"))
                            reply(b"build\n")
                            self.assertNotEqual(files(), expected)
                            self.assertEqual(children(p.pid), [pid])
                            p.stdin.write(b"quit\n")
                            p.stdin.flush()
                        elif mode == "reject":
                            src.write_text(good.replace("Int", "Bool"))
                            reply(b"build\n", b"error\n")
                        elif mode == "stale":
                            (tool / "mix.exs").write_text("# drift\n")
                            p.stdin.write(b"build\n")
                            p.stdin.flush()
                        else:
                            p.stdin.close()
                        self.assertEqual(p.wait(45), int(mode in ("reject", "stale")))
                        with self.assertRaises(ProcessLookupError):
                            os.kill(pid, 0)
                    finally:
                        if p.poll() is None:
                            p.kill()
                        shutil.copy(ROOT / "mix.exs", tool)


if __name__ == "__main__":
    unittest.main()
