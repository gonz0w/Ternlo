"""Rebuild the reviewed model in isolation and compare all bootstrap paths."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
INPUTS = ("Core.lean", "Contract.lean", "Examples.lean", "lean-toolchain", "probe.ternlo",
          "Safety.lean", "SafetyContract.lean", "SafetyExamples.lean", "check_cases.exs",
          "Transfers.lean", "TransfersContract.lean", "TransfersExamples.lean",
          "Actors.lean", "ActorsContract.lean", "ActorsExamples.lean",
          "Saga.lean", "SagaContract.lean", "SagaExamples.lean",
          "Lowering.lean", "LoweringContract.lean", "LoweringExamples.lean",
          "lowering.ternlo", "check_lowering.exs", "forms.erl")
OBLIGATIONS = ("Ternlo.sound", "Ternlo.complete")
SAFETY = ("Safety.lookup", "Safety.progress", "Safety.preservation",
          "Safety.covered", "Safety.uncovered", "Safety.matching")
TRANSFERS = ("Results.conserved", "Authority.pureSilent", "Authority.authorized")
LOWERING = ("Lowering.simulation", "Lowering.emission", "Lowering.boundary")
SAGA = ("Saga.conservation", "Saga.once")
ACTORS = ("Protocol.enqueue", "Protocol.receiveTyped", "Protocol.stale",
          "Protocol.dispatch", "History.resume", "History.contiguous", "History.cold")


def inventory(root):
    return "".join(f"{hashlib.sha256((root / name).read_bytes()).hexdigest()}  {name}\n"
                   for name in INPUTS)


def record(root):
    (root / "review.sha256").write_text(inventory(root))


def check(root, obligations, module="Core"):
    if (root / "review.sha256").read_text() != inventory(root):
        raise RuntimeError("stale verification inputs")
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        prefix = "" if module == "Core" else module
        for name in (module + ".lean", prefix + "Examples.lean", prefix + "Contract.lean"):
            shutil.copyfile(root / name, work / name)

        def lean(*args, source=None):
            result = subprocess.run(["lean", "-DwarningAsError=true", *args],
                                    cwd=work, env=dict(os.environ, LEAN_PATH=tmp),
                                    input=source, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, timeout=60)
            if result.returncode:
                raise RuntimeError(result.stdout)
            return result.stdout.strip()

        lean("-o", module + ".olean", module + ".lean")
        lean(prefix + "Contract.lean")
        for name in obligations:
            report = lean("--stdin", source=f"import {module}\n#print axioms {name}\n")
            if report != f"'{name}' does not depend on any axioms":
                raise RuntimeError(report)
            print(report, flush=True)
        return lean(prefix + "Examples.lean")


def compare(expected):
    compiler = HERE.parent / "compiler"
    program = """
      Fault = fun(N) -> try probe:fault(N) catch error:badarith -> badarith end end,
      Values = [probe:result(3),probe:result(-1),probe:result(0),Fault(-1),Fault(-4),probe:half(-5)],
      io:format("~s", [lists:join(",", [io_lib:format("~p",[V]) || V <- Values])]),
      halt().
    """
    for option, mode in (("--lexer", "elixir"), ("--lexer", "ternlo"), ("--frontend", "ternlo")):
        with tempfile.TemporaryDirectory() as out:
            subprocess.run([compiler / "bin/ternlo", "build", option, mode,
                            "--out", out, HERE / "probe.ternlo"], cwd=compiler,
                           check=True, timeout=120)
            actual = subprocess.check_output(
                ["erl", "+S", "2:2", "-noshell", "-pa", out, "-eval", program],
                cwd=out, text=True, timeout=30)
            if actual != expected:
                raise RuntimeError(f"{option} {mode} returned {actual!r}, Lean returned {expected!r}")
            print(f"{option} {mode} agrees with Lean on {actual}")


def compare_cases(output):
    lines = output.splitlines()
    if len(set(lines)) != 9 or len(lines) != 9 or sum(s.startswith("ok:") for s in lines) != 3:
        raise RuntimeError(f"unexpected coverage corpus: {lines}")
    subprocess.run(["mix", "run", "--no-start", HERE / "check_cases.exs", *lines],
                   cwd=HERE.parent / "compiler", check=True, timeout=120)


if __name__ == "__main__":
    pin = (HERE / "lean-toolchain").read_text().strip()
    if pin != "leanprover/lean4:v4.37.1":
        raise RuntimeError("unreviewed Lean pin")
    version = subprocess.check_output(["lean", "--version"], text=True)
    if not version.startswith("Lean (version 4.37.1,") or "6be762c4573d467cf3159beda61a8e74cc269a36" not in version:
        raise RuntimeError(version)
    print(version.strip())
    compare(check(HERE, OBLIGATIONS))
    compare_cases(check(HERE, SAFETY, "Safety"))
    check(HERE, TRANSFERS, "Transfers")
    check(HERE, ACTORS, "Actors")
    check(HERE, SAGA, "Saga")
    observations = check(HERE, LOWERING, "Lowering").splitlines()
    if [row.split(":")[0] for row in observations] != ["-1", "0", "1", "3", "8"]:
        raise RuntimeError("missing lowering observations")
    subprocess.run(["mix", "run", "--no-start", HERE / "check_lowering.exs", *observations],
                   cwd=HERE.parent / "compiler", check=True, timeout=120)
