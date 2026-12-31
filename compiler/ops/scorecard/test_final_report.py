import unittest

import final_report as report
import score


class Evidence(unittest.TestCase):
    def test_cost_validation(self):
        good = dict(bundle_sha256="a"*64,
                    beam_bytes={"bench.sensor.beam":800, "Elixir.Sensor.beam":1200,
                                "sensor.beam":600},
                    builds=[[lang, 1000, 800] for n in range(5) for lang in report.final.order(n)])
        report.validate_costs(good)
        for invalid in [dict(bundle_sha256=""), dict(builds=[]),
                        dict(beam_bytes={"sensor.beam": True})]:
            with self.assertRaises(ValueError):
                report.validate_costs(dict(good, **invalid))

    def test_archive(self):
        data = score.DATA / "m20/final"
        reports, costs = report.load(data)
        groups = report.final.verify(reports)
        self.assertEqual(sum(len(rows) for rows in groups.values()), 135)
        self.assertEqual(sum(len(s["samples"]) for a in reports.values()
                             for s in a["sessions"]), 20610)
        expected = (score.DATA.parent / "M20-FINAL.md").read_text()
        self.assertIn(report.render(reports, costs), expected)
        reports["sensors"]["sessions"][-1]["setup"]["resolution"] += 1
        with self.assertRaises(ValueError):
            report.final.verify(reports)


if __name__ == "__main__":
    unittest.main()
