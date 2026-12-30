"""Rebuild the pinned #53 variants. Guest timing needs a separate approved window."""

import json
import subprocess

import campaign
import replay_comparison

REVISIONS = {
    "base": "93875a56a00ddb7235880a1ea07358b38d5ec081",
    "guards": "c82cc63b3d62b5366aba16ef8a114288d7b520dd",
    "tags": "b1d801a834ea5d03bff9e0269b3ecfb00a9ab784",
}


def profile(out, result):
    # Keep the extra program and diagnostic export out of every timed bundle.
    here = campaign.HERE
    extra = out.parent / "route"
    for args in (["bin/ternlo", "build", "--out", extra, here / "route.ternlo"],
                 ["erlc", "-Werror", "+export_all", "-o", extra, here / "score_driver.erl"],
                 ["erlc", "-Werror", "-o", extra, here / "route.erl"],
                 ["elixirc", "--warnings-as-errors", "-o", extra, here / "route.ex"]):
        subprocess.run(args, cwd=out.parent / "compiler", check=True, timeout=45)
    # The profile uses the frozen driver's repeat helper.
    (extra / "recovery_bench.beam").write_bytes((out / "recovery_bench.beam").read_bytes())
    result["profile"].extend(json.loads(campaign.local(
        extra, 1, 'io:format("~s~n",[json:encode(route:profile())])', False)))
    for directory, name in [(out, "warehouse.workflow"), (extra, "bench.route")]:
        result["bytes"][name] = (directory / (name + ".beam")).stat().st_size


if __name__ == "__main__":
    replay_comparison.main(REVISIONS, profile, __doc__)
