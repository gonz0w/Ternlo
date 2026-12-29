import json
import os
import select
import subprocess
import unittest
from unittest.mock import patch

from capacity import decision
from fence import ExitEvents, change, encode, release
from performance import routing


class Policy(unittest.TestCase):
    def setUp(self):
        self.keys = [
            dict(
                key=encode("/service/ternlo/" + k),
                value=encode(v),
                lease=str(lease),
                mod_revision=str(idx + 1),
            )
            for idx, (k, v, lease) in enumerate(
                [
                    ("leader", "h1", 22),
                    ("members/h1", "{}", 22),
                    ("members/h2", "{}", 23),
                    ("sync", json.dumps(dict(leader="h1", sync_standby="h2")), 24),
                ]
            )
        ]

    def test_leases(self):
        tx = change(1, self.keys)
        self.assertEqual(len(tx["compare"]), 4)
        self.assertEqual(
            [d["request_delete_range"]["key"] for d in tx["success"]],
            [self.keys[0]["key"], self.keys[1]["key"]],
        )
        self.assertIsNone(change(3, self.keys))
        self.assertIsNone(change(1, self.keys[:2] + self.keys[3:]))
        self.keys[1]["lease"] = "26"
        self.assertIsNone(change(1, self.keys))

    @unittest.skipUnless(hasattr(select, "kqueue"), "macOS hypervisor observer")
    def test_unreaped_guest_exit(self):
        events = ExitEvents()
        with subprocess.Popen(
            ["/bin/cat"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL
        ) as proc:
            events.arm(proc.pid)
            self.assertFalse(events.stopped(proc.pid))
            proc.stdin.close()
            # Wait for exit without reaping it. A kill(0)-only check still
            # reports this PID as alive until the context manager reaps it.
            os.waitid(os.P_PID, proc.pid, os.WEXITED | os.WNOWAIT)
            os.kill(proc.pid, 0)
            self.assertTrue(events.stopped(proc.pid))
        events.queue.close()

    @patch("fence.request")
    def test_conflict_refresh(self, request):
        live = [dict(r) for r in self.keys]
        live[2]["mod_revision"] = "12"
        request.side_effect = [{"kvs": self.keys}, {}, {"kvs": live}, {"succeeded": True}]
        self.assertEqual(release(1), "retired")
        self.assertEqual(request.call_args.args[-1]["compare"][-1]["mod_revision"], "12")
        live[0]["mod_revision"] = "14"
        request.side_effect = [{"kvs": self.keys}, {}, {"kvs": live}]
        self.assertEqual(release(1), "changed leader")

    def test_capacity(self):
        self.assertEqual(decision(75, 400000, 0, 1, 0), (2, 0))
        self.assertEqual(decision(75, 100000, 0, 1, 0), (0, 1))
        self.assertEqual(decision(2, 400000, 0, 1, 9), (0, 10))

    def test_routing(self):
        for i in (1, 2, 3):
            cfg = routing(i)
            self.assertIn("use_backend readers if read sensor !strong", cfg)
            self.assertIn("default_backend ingress", cfg)
            self.assertEqual(cfg.count("use-server h"), 3)
            self.assertIn("ssl-min-ver TLSv1.3 alpn h2,http/1.1", cfg)


if __name__ == "__main__":
    unittest.main()
