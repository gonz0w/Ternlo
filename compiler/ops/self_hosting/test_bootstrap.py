"""Offline baseline checks. Never launch a benchmark in CI."""
import copy
import unittest
import tempfile
from pathlib import Path

import bootstrap as b


class Baseline(unittest.TestCase):
    def setUp(self):
        self.data = dict(revision=b.REVISION, iterations=100, inputs=b.inputs(b.ROOT),
                         tools=dict(macOS="15.0", arch="arm64", otp="29.0.5", erts="17.0.5",
                                    elixir="1.20.4", mix="1.20.4", python="3.14.2"),
                         artifacts={name: "0"*64 for name in b.OUTPUTS},
                         rows=[[i, mode, 200000000, 10485760, 12300000 if mode == "lex" else None]
                               for i, mode in b.schedule()])

    def test_schedule_and_units(self):
        self.assertEqual(len(self.data["rows"]), 20)
        text = b.report(self.data)
        self.assertIn("0.123", text)
        self.assertIn("200.000", text)
        self.assertIn("10.00", text)

    def test_evidence(self):
        for key, bad in (("revision", "wrong"), ("iterations", 1), ("inputs", {}),
                         ("tools", {}), ("artifacts", {}), ("rows", self.data["rows"][::-1])):
            with self.assertRaises(ValueError):
                b.report(dict(self.data, **{key: bad}))
        for mode, col, value in (("lex", 4, 0), ("lex", 4, 201000000), ("warm", 4, 1),
                                 ("clean", 2, True), ("startup", 3, 0)):
            data = copy.deepcopy(self.data)
            next(row for row in data["rows"] if row[1] == mode)[col] = value
            with self.assertRaises(ValueError):
                b.report(data)

    def test_artifacts(self):
        with tempfile.TemporaryDirectory() as name:
            out = Path(name)
            for key, (_, module) in b.FILES.items():
                beam = out / (module+".beam")
                beam.write_bytes(b"FOR1"+bytes(4)+b"BEAM")
                metadata = dict(module=module, source_sha256=self.data["inputs"][key],
                                beam_sha256=b.digest(beam))
                (out / (module+".ternlo.json")).write_text(b.json.dumps(metadata))
            self.assertEqual(set(b.check(out, self.data["inputs"])), b.OUTPUTS)
            beam.write_bytes(beam.read_bytes()+b"changed")
            with self.assertRaises(ValueError):
                b.check(out, self.data["inputs"])

    def test_archive(self):
        data = b.json.loads(b.DATA.read_bytes())
        self.assertIn(b.report(data), (b.ROOT / "compiler/M21-BASELINE.md").read_text())

    def test_memory(self):
        good = "  8388608  maximum resident set size\n"
        self.assertEqual(b.rss(good), 8388608)
        for invalid in (good*2, "", "0 maximum resident set size"):
            with self.assertRaises(ValueError):
                b.rss(invalid)


if __name__ == "__main__":
    unittest.main()
