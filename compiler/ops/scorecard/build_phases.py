"""Untimed build boundary checks. Instrument disposable compiler copies only."""
from pathlib import Path
import shutil
import subprocess
import tempfile

import compile_cost as cost
from score import require

EVENTS = ("launch", "alias", "checked", "artifacts", "write", "written", "exit")
PHASES = ("startup", "mix", "dispatch", "artifacts", "write", "shutdown")


def account(events):
    """Partition synthetic observations from one monotonic clock, in input units."""
    events = list(events)
    require(tuple(name for name, _ in events) == EVENTS, "missing or reordered boundary")
    values = [v for _, v in events]
    require(all(type(v) is int for v in values), "invalid observation")
    spans = [b - a for a, b in zip(values, values[1:])]
    require(all(v > 0 for v in spans), "non-increasing observations")
    return dict(zip(PHASES, spans, strict=True))


def strip_markers(stderr, *, rejected=False):
    expected = EVENTS[1:4] if rejected else EVENTS[1:-1]
    lines = stderr.splitlines(keepends=True)
    markers = [line for line in lines if line.startswith(b"@phase ")]
    require(markers == [f"@phase {name}\n".encode() for name in expected],
            "unexpected build boundaries")
    return b"".join(line for line in lines if not line.startswith(b"@phase "))


def instrument(project):
    def before(path, target, name):
        cost.replace(path, target, f'    IO.puts(:stderr, "@phase {name}")\n' + target)

    mix = project / "mix.exs"
    task = project / "lib/mix/tasks/ternlo.build.ex"
    before(mix, "    leader = Process.group_leader()", "alias")
    before(mix, "    apply(Ternlo.Tool, :main, [args])", "checked")
    before(task, "    {us, files} =", "artifacts")
    before(task, "    File.mkdir_p!(dir)", "write")
    cost.replace(task, "    for {name, bytes} <- files do",
                 "    results = for {name, bytes} <- files do")
    cost.replace(task, "    end\n  end\nend", """    end
    IO.puts(:stderr, "@phase written")
    results
  end
end""")


def builds(root, marked):
    project = root / ("marked" if marked else "plain")
    compiler = cost.HERE.parents[1]
    for name in ("bin", "lib", "priv", "src"):
        shutil.copytree(compiler / name, project / name)
    shutil.copyfile(compiler / "mix.exs", project / "mix.exs")
    if marked:
        instrument(project)

    # Warm the toolchain separately so bootstrap messages stay out of comparisons.
    cli = project / "bin/ternlo"
    subprocess.run([cli, "build", "--out", "warm", cost.HERE / "sensor.ternlo"],
                   cwd=project, check=True, stdout=subprocess.DEVNULL, timeout=45)
    records = []
    for case in (*cost.CASES, "invalid"):
        rejected = case == "invalid"
        source = (cost.HERE if case == "sensor" else root) / (case + ".ternlo")
        out = project / case
        for _ in range(1 if rejected else 2):
            result = subprocess.run([cli, "build", "--out", case, source], cwd=project,
                                    capture_output=True, timeout=45)
            stderr = strip_markers(result.stderr, rejected=rejected) if marked else result.stderr
            files = {p.name: p.read_bytes() for p in out.iterdir()} if out.exists() else {}
            if rejected:
                require(result.returncode == 1 and b"E1001" in stderr and not files,
                        "expected type rejection without output")
            else:
                require(result.returncode == 0 and files.get(f"bench.{case}.beam"),
                        "missing successful build")
            records.append((result.stdout, stderr, files))
    return records


def smoke():
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch).resolve()
        cost.sources(root)
        (root / "invalid.ternlo").write_text("module demo\npub pure fn value() -> Bool { 1 }\n")
        require(builds(root, False) == builds(root, True), "probe changed CLI results")


if __name__ == "__main__":
    smoke()
    print("Untimed build boundaries, artifacts and diagnostics matched")
