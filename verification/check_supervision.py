"""Bounded local TLC acceptance and a deliberately incorrect reply control."""
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
DIGEST = "31fe0a81bb10c68f42b1a3fbfb9b3134122e866bfe6191869291b4d41a55191c"


def run(jar, broken):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "Supervision.tla").write_bytes((HERE / "Supervision.tla").read_bytes())
        config = (HERE / "Supervision.cfg").read_text()
        if broken:
            config = config.replace("CheckAlias = TRUE", "CheckAlias = FALSE")
        (root / "Supervision.cfg").write_text(config)
        result = subprocess.run(
            ["java", "-Xmx512m", "-XX:+UseParallelGC", "-cp", str(jar), "tlc2.TLC",
             "-workers", "1", "-deadlock", "-seed", "199", "Supervision"],
            cwd=root, timeout=120, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        print(result.stdout)
        if broken:
            if result.returncode == 0 or "Invariant ReplyIdentity is violated" not in result.stdout:
                raise SystemExit("expected the stale-reply counterexample")
        elif result.returncode or "No error has been found" not in result.stdout:
            raise SystemExit("supervision check failed")


if __name__ == "__main__":
    jar = Path(sys.argv[1]).resolve()
    if hashlib.sha256(jar.read_bytes()).hexdigest() != DIGEST:
        raise SystemExit("expected the pinned TLC 1.8.0 jar")
    run(jar, True)
    run(jar, False)
