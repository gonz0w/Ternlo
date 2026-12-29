import unittest

from discover import limit
from provision import config, router


class HostPolicy(unittest.TestCase):
    def test_admission(self):
        self.assertEqual(limit(12, 90, False), 6)
        self.assertEqual(limit(8, 1, True), 4)
        self.assertEqual(limit(2, 100, True), 2)
        self.assertEqual(limit(6, 20, False), 7)
        self.assertEqual(limit(12, 30, False), 12)
        self.assertEqual(limit(7, 40, False), 7)

    def test_one_writer_and_three_checks_per_gateway(self):
        for node in (1, 2, 3):
            text = router(node)
            self.assertEqual(text.count("shutdown-sessions"), 3)
            self.assertEqual(text.count("verifyhost h"), 7)
            self.assertIn("httpchk GET /primary", text)
            self.assertEqual(text.count("bind 127.0.0.1:1965"), 2)
            cfg = config(node, dict(replicator="", postgres="", ops=""))
            self.assertTrue(cfg["bootstrap"]["dcs"]["synchronous_mode_strict"])
            self.assertEqual(cfg["restapi"]["verify_client"], "required")


if __name__ == "__main__":
    unittest.main()
