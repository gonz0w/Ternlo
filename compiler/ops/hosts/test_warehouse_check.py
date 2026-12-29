import unittest
from tempfile import TemporaryDirectory
from pathlib import Path
from unittest.mock import Mock
from unittest.mock import patch

import warehouse_check as check


class WarehouseCheckTest(unittest.TestCase):
    def test_lost_ack_leaves_private_identifier_without_drop(self):
        with TemporaryDirectory() as tmp:
            receipt = Path(tmp) / "schema"
            def lost(sql):
                self.assertIn("CREATE SCHEMA " + receipt.read_text().strip() + ";", sql)
                self.assertEqual(receipt.stat().st_mode & 0o777, 0o600)
                raise TimeoutError()
            query = Mock(side_effect=lost)
            with self.assertRaisesRegex(RuntimeError, "unconfirmed"):
                with check.journal(query, receipt):
                    self.fail()
            query.assert_called_once()

    @patch("warehouse_check.time.monotonic", return_value=500)
    def test_reserve_cleanup_before_another_query_or_stage(self, clock):
        with self.assertRaises(TimeoutError):
            check.admit(600)
        check.admit(700)

    def test_batch_percentiles_and_incomplete_runs(self):
        samples = [
            [language, kind, value * width, width]
            for language in ("ternlo", "erlang", "elixir")
            for kind, width in (("decision", 32768), ("cold", 128), ("snapshot", 16384))
            for value in range(1, 31)
        ]
        self.assertEqual(list(check.summarize(samples).values()), [[15.5, 29]] * 9)
        with self.assertRaises(ValueError):
            check.summarize(samples[1:])
        with self.assertRaises(ValueError):
            check.summarize(samples + samples[:1])
        samples[0][-1] = 0
        with self.assertRaises(ValueError):
            check.summarize(samples)

    @patch("deploy.primary", return_value=1)
    @patch("deploy.healthy", return_value=True)
    @patch("warehouse_check.ssh")
    def test_failed_run_checks_every_guest(self, ssh, healthy, primary):
        with self.assertRaisesRegex(RuntimeError, "stopped"):
            with check.guests(check.BENCH):
                raise RuntimeError("stopped")
        self.assertEqual([c.args[0] for c in ssh.call_args_list], list(check.IDS))
        self.assertEqual(healthy.call_count, 6)


if __name__ == "__main__":
    unittest.main()
