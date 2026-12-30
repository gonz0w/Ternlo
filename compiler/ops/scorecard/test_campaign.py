import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path
import campaign


class CampaignTest(unittest.TestCase):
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
