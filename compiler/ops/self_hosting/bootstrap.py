"""#104 macOS baseline. Default to a single untimed correctness round."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
from statistics import median
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
DATA = ROOT / "compiler/measurements/m21/bootstrap.json"
REVISION = "31cd90b45e21fd2d3570270c743c782c3426d486"
FILES = {
    "decoder": ("examples/sensors/src/wire.ternlo", "sensors.wire"),
    "collections": ("examples/core/src/collections.ternlo", "core.collections"),
    "audit": ("compiler/test/self_hosting/capabilities.ternlo", "audit.capabilities"),
}
OUTPUTS = {name+ext for _, name in FILES.values() for ext in (".beam", ".ternlo.json")}
MODES = ("startup", "lex", "clean", "warm")
BATCH = 100


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inputs(root):
    return {key: digest(root / path) for key, (path, _) in FILES.items()}


def schedule():
    for i in range(5):
        # Both CLI processes use the same bootstrap directory in this round.
        order = [MODES, ("clean", "warm", "lex", "startup"),
                 ("lex", "clean", "warm", "startup"), ("startup", "clean", "warm", "lex")]
        for mode in order[i % len(order)]:
            yield i, mode


def rss(stderr):
    found = re.findall(r"^[ \t]*(\d+)[ \t]+maximum resident set size[ \t]*$", stderr, re.M)
    require(len(found) == 1 and int(found[0]) > 0, "missing or ambiguous macOS RSS")
    return int(found[0])


def spread(values, divisor, digits):
    low, mid, high = [f"{n/divisor:.{digits}f}" for n in (min(values), median(values), max(values))]
    return f"{mid} [{low}, {high}]"


def report(data, revision=REVISION):
    require(data["revision"] == revision and data["iterations"] == BATCH, "wrong protocol")
    require(data["inputs"] == inputs(ROOT), "fixture drift")
    hashes = data["artifacts"]
    require(set(hashes) == OUTPUTS and all(re.fullmatch("[0-9a-f]{64}", v)
                                           for v in hashes.values()), "artifact inventory drift")
    tools = data["tools"]
    require(set(tools) == {"macOS", "arch", "otp", "erts", "elixir", "mix", "python"} and
            all(re.fullmatch(r"[a-zA-Z0-9_.-]+", v) for v in tools.values()), "tool identity")
    rows = data["rows"]
    require([tuple(row[:2]) for row in rows] == list(schedule()), "missing or reordered command")
    for _, mode, wall, peak, batch in rows:
        require(type(wall) is int and wall > 0 and type(peak) is int and peak > 0, "invalid cost")
        if mode == "lex":
            require(type(batch) is int and 0 < batch < wall, "invalid lexer batch")
        else:
            require(batch is None, "unexpected inner interval")
    lines = ["| Command | Wall (ms) | Peak RSS (MiB) |", "|---|---:|---:|"]
    for mode in MODES:
        group = [r for r in rows if r[1] == mode]
        wall = spread([r[2] for r in group], 1e6, 3)
        peak = spread([r[3] for r in group], 2**20, 2)
        lines.append(f"| {mode} | {wall} | {peak} |")
    inner = spread([r[4] for r in rows if r[1] == "lex"], BATCH*1e6, 3)
    lines += ["", f"Resident lexing per three-module pass took {inner} ms.", "",
              "| Tool or platform | Version |", "|---|---|"]
    lines.extend(f"| {k} | {tools[k]} |" for k in sorted(tools))
    return "\n".join(lines)+"\n"


def check(out, identity):
    require({p.name for p in out.iterdir()} == OUTPUTS, "unexpected build output")
    for key, (_, module) in FILES.items():
        beam = out / (module+".beam")
        meta = json.loads((out / (module+".ternlo.json")).read_bytes())
        raw = beam.read_bytes()
        require(raw[:4] == b"FOR1" and raw[8:12] == b"BEAM" and
                meta["module"] == module and meta["beam_sha256"] == digest(beam) and
                meta["source_sha256"] == identity[key], "artifact mismatch")
    return {k: digest(out / k) for k in sorted(OUTPUTS)}


def run(args, cwd, deadline, *, build=None, measure=False):
    env = os.environ.copy()
    for k in ("ERL_FLAGS", "ERL_AFLAGS", "ERL_ZFLAGS", "ERL_COMPILER_OPTIONS", "ERL_LIBS",
              "ELIXIR_ERL_OPTIONS", "MIX_BUILD_ROOT", "MIX_BUILD_PATH", "MIX_TARGET"):
        env.pop(k, None)
    env.update(MIX_ENV="dev", ERL_FLAGS="+S 2:2", LC_ALL="C")
    if build:
        env["MIX_BUILD_PATH"] = str(build)
    if measure:
        power()
        args = ["/usr/bin/time", "-l", *args]
    limit = min(45, deadline-time.monotonic())
    require(limit > 0, "campaign expired")
    start = time.monotonic_ns() if measure else None
    with subprocess.Popen(args, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          start_new_session=True) as process:
        try:
            stdout, stderr = process.communicate(timeout=limit)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            raise
        wall = time.monotonic_ns()-start if measure else None
        if process.returncode:
            raise RuntimeError(stderr.decode(errors="replace")[-1500:])
    return stdout, wall, rss(stderr.decode()) if measure else None


def power():
    require(b"AC Power" in subprocess.check_output(["pmset", "-g", "batt"], timeout=3),
            "AC power required")


def campaign(tmp, timed, *, candidate=None):
    deadline = time.monotonic()+550
    if timed:
        require(platform.system() == "Darwin", "requires macOS time -l")
        power()
    paths = ["compiler/"+p for p in ("lib", "src", "priv", "bin", "mix.exs",
                                     "ops/self_hosting/lexer.sha256")]
    revision = candidate or REVISION
    if candidate:
        paths.extend("compiler/ops/self_hosting/"+name+".ternlo"
                     for name in ("literals", "scanner", "spans", "utf8", "words"))
        baseline = json.loads(DATA.read_bytes())
        report(baseline)
    archive, _, _ = run(["git", "archive", "--format=tar", revision, *paths,
                         *(path for path, _ in FILES.values())], ROOT, deadline)
    (tmp / "source.tar").write_bytes(archive)
    run(["tar", "-xf", "source.tar"], tmp, deadline)
    project = tmp / "compiler"
    identity = inputs(tmp)
    require(identity == inputs(ROOT), "input drift")
    corpus = tmp / "corpus"
    corpus.mkdir()
    for key, (path, _) in FILES.items():
        shutil.copyfile(tmp / path, corpus / (key+".ternlo"))
    pins = project / "ops/self_hosting/lexer.sha256"
    control = project / "_build" / "control"
    run(["mix", "compile", "--warnings-as-errors"], project, deadline, build=control)

    def probe(mode):
        return ["mix", "run", "--no-compile", "--no-start", HERE / "bootstrap.exs",
                mode, str(BATCH if timed else 0), corpus, pins, "ternlo" if candidate else "elixir"]

    versions, _, _ = run(probe("versions"), project, deadline, build=control)
    tools = dict(json.loads(versions), macOS=platform.mac_ver()[0], arch=platform.machine(),
                 python=platform.python_version())
    if candidate:
        require(tools == baseline["tools"], "baseline tool mismatch")
    rows, artifacts = [], None
    for i, mode in schedule():
        if not timed and i:
            break
        if mode in ("startup", "lex"):
            result, wall, peak = run(probe(mode), project, deadline, build=control, measure=timed)
            if mode == "startup":
                require(result.strip() == b"ready", "startup failed")
            elif not timed:
                require(result.strip() == b"verified", "lexer failed")
        else:
            build = project / "_build" / f"build-{i}"
            require((not build.exists()) if mode == "clean" else
                    (build / "lib/ternlo/ebin/Elixir.Ternlo.Lexer.beam").is_file(),
                    "unexpected bootstrap state")
            out = tmp / f"{mode}-{i}"
            require(not out.exists(), "existing output")
            flags = ["--lexer", "ternlo"] if candidate else []
            _, wall, peak = run([project / "bin/ternlo", "build", *flags, "--out", out, corpus],
                                project, deadline, build=build, measure=timed)
            current = check(out, identity)
            if candidate:
                require(current == baseline["artifacts"], "baseline artifact mismatch")
            if artifacts is None:
                artifacts = current
            require(artifacts == current, "output drift")
        if timed:
            rows.append([i, mode, wall, peak, int(result) if mode == "lex" else None])
        require(shutil.disk_usage(tmp).free > 10*2**30 and
                sum(p.stat().st_size for p in tmp.rglob("*") if p.is_file()) < 2**31,
                "storage bound")
    if timed:
        power()
        require(time.monotonic() < deadline, "campaign expired")
        data = dict(revision=revision, iterations=BATCH, tools=tools, inputs=identity,
                    artifacts=artifacts, rows=rows)
        if candidate:
            data["lexer"] = "ternlo"
        report(data, revision)
        return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--report", action="store_true")
    mode.add_argument("--measure", type=Path)
    args = parser.parse_args()
    if args.report:
        print(report(json.loads(DATA.read_bytes())), end="")
    else:
        with tempfile.TemporaryDirectory() as directory:
            if args.measure:
                with args.measure.open("x") as fp:
                    json.dump(campaign(Path(directory).resolve(), True), fp, indent=2, sort_keys=True)
                    fp.write("\n")
            else:
                campaign(Path(directory).resolve(), False)
                print("Bootstrap checks passed")
