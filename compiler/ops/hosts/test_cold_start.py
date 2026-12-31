"""Disconnected cold-start policy, no machine or network access."""
import unittest
from unittest.mock import patch

import cold_start as c


class Recovery(unittest.TestCase):
    def setUp(self):
        self.started = []
        self.resumed = []
        self.nodes = {}
        for n in (1, 2, 3):
            self.nodes[n] = dict(node=n, boot=f"old{n}", cluster=101, member=n,
                                 members=[1, 2, 3], system="42", timeline="2", checkpoint="0/AB",
                                 standby=n != 2, options="a" * 64, stopped=True, paused=True,
                                 fenced=True, leader="", clean=True, pending=False,
                                 controller="stopped", patroni="", streaming=False)
        self.record = c.capture(2, self.call)
        for n, row in self.nodes.items():
            row.update(boot=f"new{n}", controller="running", patroni="stopped")

    def call(self, n, action, expected=None):
        row = self.nodes[n]
        if action == "inspect":
            return row.copy()
        self.assertEqual(row, expected)
        if action == "start":
            self.started.append(n)
            row.update(stopped=False, patroni="running")
            for x in self.nodes.values():
                x.update(leader="h2", streaming=len(self.started) == 3)
            return True
        if action == "resume":
            self.resumed.append(n)
            for node in self.nodes.values():
                node["paused"] = False
            return True
        self.fail(action)

    def test_preserves_roles_then_resumes_once(self):
        c.recover(self.record, self.call)
        self.assertEqual(self.started, [2, 1, 3])
        self.assertEqual(self.resumed, [2])

    def test_no_action_on_ambiguous_history_or_unfenced_cluster(self):
        for key, value in dict(boot="old3", cluster=0, member=2, members=[1, 3], system="99",
                               timeline="3", checkpoint="0/CA", standby=False, options="",
                               stopped=False, paused=False, fenced=False, leader="h1", clean=False,
                               pending=True, controller="held", patroni="running").items():
            with self.subTest(key=key):
                old = self.nodes[3][key]
                self.nodes[3][key] = value
                with self.assertRaises(c.Refused):
                    c.recover(self.record, self.call)
                self.nodes[3][key] = old
        self.assertEqual(self.started + self.resumed, [])

    def test_wrong_record_rejected(self):
        with self.assertRaises(c.Refused):
            c.recover(dict(self.record, writer=1), self.call)
        self.assertEqual(self.started, [])

    def test_lost_reply_or_changed_pause_stops_sequence(self):
        def call(n, action, expected=None):
            result = self.call(n, action, expected)
            if action == "start":
                self.nodes[3]["paused"] = False
            return result

        with self.assertRaises(c.Refused):
            c.recover(self.record, call)
        self.assertEqual(self.started, [2])
        self.assertEqual(self.resumed, [])

    def test_lost_response_never_reissues_start(self):
        def call(n, action, expected=None):
            result = self.call(n, action, expected)
            if action == "start":
                raise TimeoutError()
            return result

        with self.assertRaises(TimeoutError):
            c.recover(self.record, call)
        self.assertEqual(self.started, [2])
        self.assertEqual(self.resumed, [])

    def test_resume_requires_confirmation(self):
        def call(n, action, expected=None):
            return True if action == "resume" else self.call(n, action, expected)

        with self.assertRaises(c.Refused):
            c.recover(self.record, call, wait=0)

    def test_guest_refuses_local_drift_before_mutation(self):
        before = self.nodes[1]
        for action, change in [("start", dict(standby=False)), ("resume", dict(paused=False))]:
            with patch.object(c, "inspect", return_value=dict(before, **change)), \
                    patch.object(c, "run") as run:
                with self.assertRaises(c.Refused):
                    c.guest(action, before)
                run.assert_not_called()

    def test_reject_changed_options_or_alternate_data(self):
        with self.assertRaises(c.Refused):
            c.options(b"postgres -D /data/pg", "0" * 64)
        other = b"postgres -D /another"
        with self.assertRaises(c.Refused):
            c.options(other, c.hashlib.sha256(other).hexdigest())

    def test_timeout_never_resumes(self):
        def call(n, action, expected=None):
            result = self.call(n, action, expected)
            if action == "inspect":
                result["streaming"] = False
            return result

        with self.assertRaises(c.Refused):
            c.recover(self.record, call, wait=0)
        self.assertEqual(self.started, [2, 1, 3])
        self.assertEqual(self.resumed, [])


if __name__ == "__main__":
    unittest.main()
