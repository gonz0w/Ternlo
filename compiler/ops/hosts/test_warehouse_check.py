import unittest
from unittest.mock import patch

import warehouse_check as check


class WarehouseCheckTest(unittest.TestCase):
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
