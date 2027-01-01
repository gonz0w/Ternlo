"""Scripted observations only. No sleeps, OS process operations or container runtime."""
from dataclasses import replace
import unittest

import offline_supervisor as model


class Runtime:
    def __init__(self, **changes):
        self.values = {
            "create": True,
            "inspect": model.PROFILE,
            "forms": 100,
            "drain": (10, 5),
            "exit_order": ("worker", "helper", "driver"),
            "success": True,
            "artifact_size": 200,
            "read_artifact": 200,
            "owned": True,
            "cancel": True,
            "exited": (20, 21, 10),
            "reaped": (21, 20, 10),
            "empty": True,
            "scratch_peak": 300,
            "scratch_removed": True,
            "removed": True,
        }
        self.values.update(changes)
        self.calls = []
        self.deadlines = {}
        self.delays = {}
        self.foreign = set()
        self.now = 0

    def request(self, action, run, deadline):
        self.calls.append(action)
        self.deadlines[action] = deadline
        self.now += self.delays.get(action, 1)
        if self.now >= deadline:
            self.now = deadline
            raise TimeoutError
        value = self.values.get(action)
        if isinstance(value, Exception):
            raise value
        if callable(value):
            value = value(run)
        owner = model.Run() if action in self.foreign else run
        return model.Observation(owner, action, self.now, value)


def members(run):
    return {"driver": (10, 10, run.boundary),
            "worker": (20, 20, run.boundary),
            "helper": (21, 20, run.boundary)}


class SupervisorTests(unittest.TestCase):
    def runtime(self, **changes):
        return Runtime(**{"members": members, **changes})

    def test_complete_offline_pass_and_single_budget(self):
        runtime = self.runtime()
        self.assertEqual(model.supervise(runtime), "simulated")
        self.assertEqual(runtime.calls, [
            "create", "inspect", "forms", "members", "drain", "exit_order", "success",
            "artifact_size", "read_artifact", "owned", "exited", "reaped",
            "empty", "scratch_peak", "scratch_removed", "removed"])
        for action, deadline in runtime.deadlines.items():
            self.assertEqual(deadline, 50000 if runtime.calls.index(action) < 9 else 60000)

    def test_each_profile_constraint_is_checked_before_work(self):
        for field, value in {
            "host": "other", "runtime": "other", "image": "latest", "init": False,
            "private_pid": False, "observable_cgroup": False, "unprivileged": False,
            "network": True, "host_mounts": True, "cpu_millis": 0, "memory": 0,
            "pids": 1, "scratch": 0, "read_only": False,
        }.items():
            with self.subTest(field=field):
                runtime = self.runtime(inspect=replace(model.PROFILE, **{field: value}))
                self.assertEqual(model.supervise(runtime), "inspect")
                self.assertNotIn("forms", runtime.calls)
                self.assertIn("cancel", runtime.calls)

    def test_membership_and_group_controls(self):
        for change in [
            lambda run: {"helper": (21, 20, object())},
            lambda run: {"worker": (20, 10, run.boundary)},
            lambda run: {"helper": (20, 20, run.boundary)},
            lambda run: {"driver": (0, 10, run.boundary)},
        ]:
            runtime = self.runtime(members=lambda run: members(run) | change(run))
            self.assertEqual(model.supervise(runtime), "members")
            self.assertNotIn("read_artifact", runtime.calls)
        self.assertEqual(model.supervise(self.runtime(members={})), "members")

    def test_run_identity_covers_teardown(self):
        reference = self.runtime()
        model.supervise(reference)
        for action in reference.calls:
            with self.subTest(action=action):
                runtime = self.runtime()
                runtime.foreign.add(action)
                self.assertNotEqual(model.supervise(runtime), "simulated")
                if action == "owned":
                    self.assertNotIn("removed", runtime.calls)

    def test_creation_reply_cannot_stand_in_for_cleanup(self):
        runtime = self.runtime()
        original = runtime.request
        replies = {}

        def request(action, run, deadline):
            reply = original(action, run, deadline)
            replies[action] = reply
            if action == "empty":
                return replace(replies["create"], at_ms=reply.at_ms)
            return reply

        runtime.request = request
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertNotIn("removed", runtime.calls)

    def test_uncertain_create_reconciles_before_cancelling(self):
        runtime = self.runtime(create=ConnectionError())
        self.assertEqual(model.supervise(runtime), "contact")
        self.assertEqual(runtime.calls[:3], ["create", "owned", "cancel"])
        self.assertEqual(runtime.calls[-1], "removed")
        runtime = self.runtime(create=None, owned=False)
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertEqual(runtime.calls, ["create", "owned"])

    def test_eof_and_driver_exit_do_not_prove_worker_exit(self):
        for order in [("driver", "worker", "helper"), ("driver",), (), None]:
            runtime = self.runtime(drain=(0, 0), exit_order=order)
            self.assertEqual(model.supervise(runtime), "exit_order")
            self.assertIn("cancel", runtime.calls)
            self.assertNotIn("read_artifact", runtime.calls)

    def test_timeout_includes_startup_and_drain(self):
        for action in ["create", "members", "drain", "read_artifact"]:
            with self.subTest(action=action):
                runtime = self.runtime()
                runtime.delays[action] = 50000
                self.assertEqual(model.supervise(runtime), "timeout")
                self.assertEqual(runtime.deadlines["cancel"], 60000)
                self.assertEqual(runtime.calls[-1], "removed")
        runtime = self.runtime()
        runtime.delays.update(create=30000, drain=20000)
        self.assertEqual(model.supervise(runtime), "timeout")

    def test_cleanup_timeout_never_renews_the_deadline(self):
        runtime = self.runtime()
        runtime.delays.update(drain=50000, cancel=6000, reaped=4000)
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertEqual(runtime.now, 60000)
        self.assertNotIn("removed", runtime.calls)

    def test_late_or_regressing_clock_is_rejected(self):
        for instant in [0, 50000]:
            runtime = self.runtime()
            original = runtime.request

            def request(action, run, deadline):
                reply = original(action, run, deadline)
                return replace(reply, at_ms=instant) if action == "drain" else reply

            runtime.request = request
            self.assertNotEqual(model.supervise(runtime), "simulated")

    def test_cleanup_evidence_is_independent_and_required(self):
        for action in ["owned", "exited", "reaped", "empty", "scratch_removed", "removed"]:
            with self.subTest(action=action):
                runtime = self.runtime(**{action: False})
                self.assertEqual(model.supervise(runtime), "cleanup")
        runtime = self.runtime(drain=ConnectionError(), cancel=ConnectionError())
        self.assertEqual(model.supervise(runtime), "cleanup")

    def test_failed_worker_cannot_supply_an_artifact(self):
        runtime = self.runtime(success=False)
        self.assertEqual(model.supervise(runtime), "worker")
        self.assertNotIn("read_artifact", runtime.calls)

    def test_process_receipts_cover_exactly_the_observed_members(self):
        for action in ["exited", "reaped"]:
            for receipt in [(10, 20), (10, 20, 22), (10, 20, 20, 21)]:
                with self.subTest(action=action, receipt=receipt):
                    runtime = self.runtime(**{action: receipt})
                    self.assertEqual(model.supervise(runtime), "cleanup")
                    self.assertNotIn("removed", runtime.calls)

    def test_non_boolean_profile_flag_is_rejected(self):
        profile = replace(model.PROFILE, network=0)
        self.assertEqual(model.supervise(self.runtime(inspect=profile)), "inspect")

    def test_resource_limits_and_oversize_before_read(self):
        mib = 1024 * 1024
        limits = dict(forms=16 * mib, artifact_size=4 * mib, read_artifact=4 * mib,
                      drain=(65535, 1), scratch_peak=24 * mib)
        self.assertEqual(model.supervise(self.runtime(**limits)), "simulated")
        for field, excess in [("forms", 16 * mib + 1), ("artifact_size", 4 * mib + 1),
                              ("drain", (65535, 2)), ("scratch_peak", 24 * mib + 1)]:
            with self.subTest(field=field):
                runtime = self.runtime(**(limits | {field: excess}))
                self.assertEqual(model.supervise(runtime), field)
                if field != "scratch_peak":
                    self.assertNotIn("read_artifact", runtime.calls)
                self.assertEqual(runtime.calls[-1], "removed")

    def test_missing_or_invalid_counts_are_rejected(self):
        for changes in [dict(forms=-1), dict(artifact_size=True), dict(artifact_size=0),
                        dict(read_artifact=199), dict(drain=(1, -1)), dict(drain=None),
                        dict(scratch_peak=299)]:
            with self.subTest(changes=changes):
                self.assertNotEqual(model.supervise(self.runtime(**changes)), "simulated")


if __name__ == "__main__":
    unittest.main()
