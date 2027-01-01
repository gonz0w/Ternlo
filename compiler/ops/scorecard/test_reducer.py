import unittest

import reducer_report
import reducer
import score


class ReplayComparison(unittest.TestCase):
    def test_both_versions_and_all_three_arms(self):
        builds = reducer.bundles({"base": b"a", "inline": b"b"})
        self.assertEqual(len(builds), 6)
        for name, data in builds.items():
            self.assertEqual(data, b"a" if name.startswith("base_") else b"b")
        self.assertEqual(reducer.expression("inline_fresh", 1, 2),
                         "drift_driver:run(fresh,1,2)")
        self.assertEqual(reducer.expression("base_profile", 1, 2),
                         "final_driver:run(profile,1,2)")
        with self.assertRaises(ValueError):
            reducer.expression("base_mixed", 1, 2)
        with self.assertRaises(ValueError):
            reducer.verify({})

    def test_each_guest_sees_both_build_orders_for_every_arm(self):
        builds = reducer.bundles({"base": b"a", "inline": b"b"})
        turns = list(reducer.campaign.schedule(builds, start_index=reducer.start_index))
        self.assertEqual(len(turns), 90)
        for guest in (1, 2, 3):
            for arm in ("original", "fresh", "profile"):
                first = []
                for run in range(5):
                    names = [k for r, g, _, k in turns
                             if r == run and g == guest and k.endswith("_" + arm)]
                    self.assertCountEqual(names, ["base_" + arm, "inline_" + arm])
                    first.append(names[0])
                self.assertIn(first.count("base_" + arm), (2, 3))

    def test_costs(self):
        data = {key: dict(revision=sha, sha256=str(i)*64,
                          beam_bytes={"warehouse.stock.beam": 123, "bench.sum.beam": 456})
                for i, (key, sha) in enumerate(reducer.REVISIONS.items())}
        reducer_report.validate_costs(data)
        data["inline"]["beam_bytes"]["bench.sum.beam"] = False
        with self.assertRaises(ValueError):
            reducer_report.validate_costs(data)

    def test_evidence(self):
        raw = reducer.read(score.DATA / "m20/reducers")
        costs = score.read(score.DATA / "m20/reducers/costs.json")
        report = reducer_report.render(raw, costs)
        self.assertIn(report, (score.DATA.parent / "M20-REDUCERS.md").read_text())
        groups = reducer.verify(raw)
        self.assertEqual(sum(map(len, groups.values())), 180)
        raw["inline_fresh"]["sessions"][-1]["setup"]["resolution"] += 1
        with self.assertRaises(ValueError):
            reducer.verify(raw)


if __name__ == "__main__":
    unittest.main()
