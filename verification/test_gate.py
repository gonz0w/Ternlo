import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


class Gate(unittest.TestCase):
    def test_workflow(self):
        workflow = (HERE.parent / ".github/workflows/ternlo.yml").read_text()
        release = workflow.split("\n  release:\n")[1]
        self.assertIn("run: sh verification/release.sh", release)
        self.assertIn("timeout-minutes: 25", release)

    def test_probe_uses_both_lexers_and_full_frontend(self):
        import gate
        from unittest.mock import patch
        with patch("builtins.print"), patch.object(gate.subprocess, "run") as build, \
                patch.object(gate.subprocess, "check_output", return_value="example"):
            gate.compare("example")
        choices = [call.args[0][2:4] for call in build.call_args_list]
        self.assertEqual(choices, [["--lexer", "elixir"], ["--lexer", "ternlo"],
                                   ["--frontend", "ternlo"]])

    def test_safety_gate(self):
        import gate
        self.assertIn("Safety.lean", gate.INPUTS)
        self.assertIn("check_cases.exs", gate.INPUTS)
        self.assertEqual(set(gate.SAFETY), {
            "Safety.progress", "Safety.preservation", "Safety.lookup",
            "Safety.covered", "Safety.uncovered", "Safety.matching",
        })

    def test_transfer_gate(self):
        import gate
        self.assertIn("Transfers.lean", gate.INPUTS)
        self.assertEqual(set(gate.TRANSFERS), {
            "Results.conserved", "Authority.pureSilent", "Authority.authorized",
        })

    def test_actor_gate(self):
        import gate
        self.assertIn("Actors.lean", gate.INPUTS)
        self.assertEqual(set(gate.ACTORS), {
            "Protocol.enqueue", "Protocol.receiveTyped", "Protocol.stale",
            "Protocol.dispatch", "History.resume", "History.contiguous", "History.cold",
        })

    def test_saga_gate(self):
        import gate
        self.assertIn("Saga.lean", gate.INPUTS)
        self.assertEqual(set(gate.SAGA), {"Saga.conservation", "Saga.once"})

    def test_lowering_gate(self):
        import gate
        self.assertIn("Lowering.lean", gate.INPUTS)
        self.assertIn("lowering.ternlo", gate.INPUTS)
        self.assertIn("check_lowering.exs", gate.INPUTS)
        self.assertEqual(set(gate.LOWERING), {
            "Lowering.simulation", "Lowering.emission", "Lowering.boundary",
        })
        self.assertIn("forms.erl", gate.INPUTS)

    def test_missing_input(self):
        import gate
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(FileNotFoundError):
                gate.record(Path(tmp))

    def test_rejections(self):
        for name, body, reason in [
            ("placeholder", "theorem witness : True := by sorry", "sorry"),
            ("assumption", "axiom extra : True\ntheorem witness : True := extra", "extra"),
            ("indirect", "axiom extra : True\ntheorem bridge : True := extra\ntheorem witness : True := bridge", "extra"),
            ("absent", "theorem other : True := trivial", "witness"),
            ("changed goal", "theorem witness : 1 = 1 := rfl", "mismatch"),
            ("stale", "theorem witness : True := trivial", "stale"),
            ("valid", "theorem witness : True := trivial", None),
        ]:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / "Core.lean").write_text(body + "\n")
                (root / "Contract.lean").write_text("import Core\nexample : True := witness\n")
                (root / "Examples.lean").write_text("import Core\n")
                (root / "lean-toolchain").write_text("fixture")
                (root / "probe.ternlo").write_text("fixture")
                import gate
                for filename in gate.INPUTS:
                    (root / filename).touch()
                gate.record(root)
                if name == "stale":
                    (root / "Core.lean").write_text(body + "\n-- changed\n")
                if reason:
                    with self.assertRaisesRegex(RuntimeError, reason):
                        gate.check(root, ["witness"])
                else:
                    gate.check(root, ["witness"])


class Schedules(unittest.TestCase):
    def test_graph(self):
        from saga import explore
        report = explore()
        self.assertIsNone(report.failure)
        self.assertEqual(report.cuts, {(i, step, cut)
                         for i, steps in enumerate(("DC", "DCF", "DCF"))
                         for step in steps for cut in ("before", "after", "ack")})
        self.assertTrue(report.finished)
        self.assertTrue(report.duplicate_ack)
        self.assertTrue(report.reordered)

    def test_removed_dedup(self):
        from saga import explore
        report = explore(dedup=False)
        self.assertEqual(report.failure, ("0D", "0C!", "0C"))


if __name__ == "__main__":
    unittest.main()
