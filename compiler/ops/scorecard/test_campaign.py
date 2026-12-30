import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path
import campaign


class CampaignTest(unittest.TestCase):
    def test_decision_variants(self):
        import decision_comparison as decisions
        self.assertEqual(list(decisions.REVISIONS), ["base", "guards", "tags"])
        self.assertEqual(len(set(decisions.REVISIONS.values())), 3)
        for rev in decisions.REVISIONS.values():
            self.assertRegex(rev, r"^[a-f0-9]{40}$")

    def test_rotate_builds_inside_each_guest_turn(self):
        builds = {"base": b"a", "loop": b"b", "direct": b"c"}
        turns = list(campaign.schedule(builds))
        self.assertEqual(len(turns), 45)
        self.assertEqual([t[2] for t in turns[:9]], [bytes([c]) for c in b"abcbcacab"])
        self.assertEqual([name for _, g, _, name in turns[::3] if g == 1],
                         ["base", "loop", "direct", "base", "loop"])
        for variant in builds:
            order = [(run, guest) for run, guest, _, key in turns if key == variant]
            self.assertEqual(order, [(r, (r + i) % 3 + 1) for r in range(5) for i in range(3)])

    @patch("campaign.healthy", return_value=True)
    @patch("campaign.ssh")
    def test_partial_variant_failure_stops_every_arm(self, ssh, health):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / "out"
            ssh.side_effect = [TimeoutError("first"), "", "", ""]
            with self.assertRaises(TimeoutError):
                campaign.compare({"a": b"a", "b": b"b"}, target, float("inf"))
            self.assertEqual(ssh.call_count, 4)
            self.assertEqual(target.read_bytes(), b"")

    @patch("campaign.healthy", return_value=True)
    @patch("campaign.ssh")
    def test_abort_once_and_verify_all(self, ssh, health):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / "report"
            ssh.side_effect = [TimeoutError("interrupted"), "", "", ""]
            with self.assertRaisesRegex(TimeoutError, "interrupted"):
                campaign.collect(b"fixture", target, float("inf"))
            self.assertEqual([c.args[0] for c in ssh.call_args_list], [1,1,2,3])
            self.assertEqual(health.call_count, 6)
            self.assertTrue(target.exists())
            with self.assertRaises(FileExistsError):
                campaign.collect(b"fixture", target, float("inf"))
            self.assertEqual(ssh.call_count, 4)

    @patch("campaign.healthy", return_value=True)
    @patch("campaign.ssh")
    def test_reserve_cleanup(self, ssh, health):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(TimeoutError):
                campaign.collect(b"fixture", Path(tmp) / "report", 0)
            self.assertEqual(ssh.call_count, 3)
            self.assertTrue(all("test ! -e" in c.args[1] for c in ssh.call_args_list))


if __name__ == "__main__":
    unittest.main()
