"""Rebuild the reviewed model in isolation and compare both bootstrap paths."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
INPUTS = ("Core.lean", "Contract.lean", "Examples.lean", "lean-toolchain", "probe.ternlo")
OBLIGATIONS = ("Ternlo.sound", "Ternlo.complete")


def inventory(root):
    return "".join(f"{hashlib.sha256((root / name).read_bytes()).hexdigest()}  {name}\n"
                   for name in INPUTS)


def record(root):
    (root / "review.sha256").write_text(inventory(root))


def check(root, obligations):
    if (root / "review.sha256").read_text() != inventory(root):
        raise RuntimeError("stale verification inputs")
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for name in ("Core.lean", "Examples.lean", "Contract.lean"):
            shutil.copyfile(root / name, work / name)

        def lean(*args, source=None):
            result = subprocess.run(["lean", "-DwarningAsError=true", *args],
                                    cwd=work, env=dict(os.environ, LEAN_PATH=tmp),
                                    input=source, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, timeout=60)
            if result.returncode:
                raise RuntimeError(result.stdout)
            return result.stdout.strip()

        lean("-o", "Core.olean", "Core.lean")
        lean("Contract.lean")
        for name in obligations:
            report = lean("--stdin", source=f"import Core\n#print axioms {name}\n")
            if report != f"'{name}' does not depend on any axioms":
                raise RuntimeError(report)
            print(report, flush=True)
        return lean("Examples.lean")


def compare(expected):
    compiler = HERE.parent / "compiler"
    program = """
      Fault = fun(N) -> try probe:fault(N) catch error:badarith -> badarith end end,
      Values = [probe:result(3),probe:result(-1),probe:result(0),Fault(-1),Fault(-4),probe:half(-5)],
      io:format("~s", [lists:join(",", [io_lib:format("~p",[V]) || V <- Values])]),
      halt().
    """
    for lexer in ("elixir", "ternlo"):
        with tempfile.TemporaryDirectory() as out:
            subprocess.run([compiler / "bin/ternlo", "build", "--lexer", lexer,
                            "--out", out, HERE / "probe.ternlo"], cwd=compiler,
                           check=True, timeout=120)
            actual = subprocess.check_output(
                ["erl", "+S", "2:2", "-noshell", "-pa", out, "-eval", program],
                cwd=out, text=True, timeout=30)
            if actual != expected:
                raise RuntimeError(f"{lexer} returned {actual!r}, Lean returned {expected!r}")
            print(f"{lexer} agrees with Lean on {actual}")


if __name__ == "__main__":
    pin = (HERE / "lean-toolchain").read_text().strip()
    if pin != "leanprover/lean4:v4.37.1":
        raise RuntimeError("unreviewed Lean pin")
    version = subprocess.check_output(["lean", "--version"], text=True)
    if not version.startswith("Lean (version 4.37.1,") or "6be762c4573d467cf3159beda61a8e74cc269a36" not in version:
        raise RuntimeError(version)
    print(version.strip())
    compare(check(HERE, OBLIGATIONS))
