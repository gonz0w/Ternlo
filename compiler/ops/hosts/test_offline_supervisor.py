"""Scripted observations only. No sleeps, OS process operations or container runtime."""
from dataclasses import replace
import unittest

import offline_supervisor as model


class Runtime:
    def __init__(self, **changes):
        self.values = {
            "create": "created",
            "reconcile_create": "created",
            "start": "started",
            "reconcile_start": "started",
            "takeover": True,
            "recovered_members": members,
            "inspect": model.PROFILE,
            "forms": 100,
            "drain": (10, 5),
            "exit_order": ("worker", "helper", "driver"),
            "success": True,
            "artifact_size": 200,
            "read_artifact": 200,
            "leaf_present": True,
            "init_wait": 1,
            "handles_closed": True,
            "unmounted": True,
            "cancel": True,
            "exited": (1, 20, 21, 10),
            "reaped": (21, 20, 10),
            "empty": True,
            "scratch_peak": 300,
            "scratch_removed": True,
            "removed": True,
        }
        self.values.update(changes)
        self.calls = []
        self.requests = []
        self.control = {}
        self.quarantined = False
        self.deadlines = {}
        self.delays = {}
        self.foreign = set()
        self.now = 0

    def request(self, request):
        self.requests.append(request)
        action, run, deadline = request.action, request.run, request.deadline
        self.calls.append(action)
        self.deadlines[action] = deadline
        self.now += self.delays.get(action, 1)
        if self.now >= deadline:
            self.now = deadline
            raise TimeoutError
        value = self.values.get(action)
        if isinstance(value, Exception):
            raise value
        if action in ("artifact_size", "read_artifact") and not callable(value):
            value = artifact(run, value)
        if callable(value):
            value = value(run)
        if action in self.foreign:
            request = replace(request, run=model.Run())
        return model.Observation(request, self.now, value, self.control.get(action, 0))


def artifact(run, size):
    return model.Artifact(1, run.descriptor, size, size, complete=True, eof=True)


def members(run):
    return {"init": (1, 1, run.boundary),
            "driver": (10, 10, run.boundary),
            "worker": (20, 20, run.boundary),
            "helper": (21, 20, run.boundary)}


class SupervisorTests(unittest.TestCase):
    def runtime(self, **changes):
        return Runtime(**{"members": members, **changes})

    def test_delayed_create_after_empty_lookup(self):
        # A lookup with no visible container cannot settle a pending request.
        replies = iter(["pending_empty", "created"])
        runtime = self.runtime(create=ConnectionError(), reconcile_create=lambda run: next(replies))
        self.assertEqual(model.supervise(runtime), "contact")
        self.assertEqual(runtime.calls, [
            "create", "reconcile_create", "reconcile_create", "empty", "removed"])
        self.assertNotIn("start", runtime.calls)

        runtime = self.runtime(create=ConnectionError(), reconcile_create="pending_empty")
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertNotIn("removed", runtime.calls)
        calls = runtime.calls.copy()
        self.assertEqual(model.supervise(runtime), "quarantined")
        self.assertEqual(runtime.calls, calls)

    def test_reentry_blocked_until_terminal_cleanup(self):
        def during_lookup(run):
            self.assertEqual(model.supervise(runtime), "quarantined")
            return "absent"

        runtime = self.runtime(create=ConnectionError(), reconcile_create=during_lookup)
        self.assertEqual(model.supervise(runtime), "contact")
        self.assertEqual(runtime.calls.count("create"), 1)
        runtime.values["create"] = "created"
        self.assertEqual(model.supervise(runtime), "simulated")
        self.assertIsNot(runtime.requests[0].run, runtime.requests[-1].run)

    def test_complete_offline_pass_and_single_budget(self):
        runtime = self.runtime()
        self.assertEqual(model.supervise(runtime), "simulated")
        self.assertEqual(runtime.calls, [
            "create", "inspect", "start", "members", "forms", "drain", "exit_order", "success",
            "artifact_size", "read_artifact", "leaf_present", "exited", "reaped", "init_wait",
            "empty", "scratch_peak", "handles_closed", "unmounted", "scratch_removed", "removed"])
        for action, deadline in runtime.deadlines.items():
            self.assertEqual(deadline, 50000 if runtime.calls.index(action) < 10 else 60000)

    def test_each_profile_constraint_is_checked_before_work(self):
        for field, value in {
            "host": "other", "runtime": "other", "image": "latest", "init": False,
            "private_pid": False, "observable_cgroup": False, "unprivileged": False,
            "network": True, "host_mounts": True, "cpu_millis": 0, "memory": 0,
            "mounts": model.PROFILE.mounts + (("/etc/resolv.conf", "host"),),
            "cgroup_driver": "other", "exclusive_parent": False,
            "pids": 1, "scratch": 0, "read_only": False,
        }.items():
            with self.subTest(field=field):
                runtime = self.runtime(inspect=replace(model.PROFILE, **{field: value}))
                self.assertEqual(model.supervise(runtime), "inspect")
                self.assertNotIn("forms", runtime.calls)
                self.assertNotIn("start", runtime.calls)

    def test_membership_and_group_controls(self):
        for change in [
            lambda run: {"init": (1, 1, object())},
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
                if action == "leaf_present":
                    self.assertNotIn("removed", runtime.calls)

    def test_creation_reply_cannot_stand_in_for_cleanup(self):
        runtime = self.runtime()
        original = runtime.request
        replies = {}

        def request(query):
            action = query.action
            reply = original(query)
            replies[action] = reply
            if action == "empty":
                return replace(replies["create"], at_ms=reply.at_ms)
            return reply

        runtime.request = request
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertNotIn("removed", runtime.calls)

    def test_terminal_negative_never_cancels_an_unstarted_fixture(self):
        for changes in [dict(create=ConnectionError(), reconcile_create="absent"),
                        dict(start=ConnectionError(), reconcile_start="not_started")]:
            runtime = self.runtime(**changes)
            self.assertEqual(model.supervise(runtime), "contact")
            self.assertNotIn("cancel", runtime.calls)
            self.assertEqual(runtime.calls[-2:], ["empty", "removed"])

    def test_pending_start_must_settle_before_cancellation(self):
        replies = iter(["pending_empty", "started"])
        runtime = self.runtime(start=ConnectionError(), reconcile_start=lambda run: next(replies))
        self.assertEqual(model.supervise(runtime), "contact")
        self.assertEqual(runtime.calls[3:5], ["reconcile_start", "reconcile_start"])
        self.assertIn("cancel", runtime.calls)
        self.assertNotIn("forms", runtime.calls)
        self.assertFalse(runtime.quarantined)
        for status in ["pending_empty", None, True]:
            runtime = self.runtime(start="pending", reconcile_start=status)
            self.assertEqual(model.supervise(runtime), "cleanup")
            self.assertNotIn("cancel", runtime.calls)
            self.assertTrue(runtime.quarantined)

    def test_watchdog_inherits_run_and_deadline(self):
        runtime = self.runtime(start=model.ObserverLost())
        runtime.delays["start"] = 49000
        self.assertEqual(model.supervise(runtime), "observer")
        self.assertEqual(runtime.calls[3:5], ["takeover", "reconcile_start"])
        for request in runtime.requests[3:]:
            self.assertIs(request.run, runtime.requests[0].run)
            self.assertTrue(request.watchdog)
            self.assertEqual(request.deadline, 60000)
        self.assertIn("cancel", runtime.calls)
        runtime = self.runtime(drain=model.ObserverLost(), takeover=False)
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertEqual(runtime.calls[-1], "takeover")
        self.assertTrue(runtime.quarantined)

    def test_watchdog_cannot_renew_budget_or_use_foreign_evidence(self):
        runtime = self.runtime(start=model.ObserverLost())
        runtime.delays.update(start=49000, takeover=11000)
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertEqual(runtime.now, 60000)
        self.assertTrue(runtime.quarantined)
        for action in ("takeover", "reconcile_start", "cancel", "recovered_members"):
            with self.subTest(action=action):
                runtime = self.runtime(start=model.ObserverLost())
                runtime.foreign.add(action)
                self.assertEqual(model.supervise(runtime), "cleanup")
                self.assertNotIn("removed", runtime.calls)
                self.assertTrue(runtime.quarantined)

    def test_replayed_pending_reply_cannot_settle_the_next_poll(self):
        runtime = self.runtime(create=ConnectionError(), reconcile_create="pending_empty")
        original = runtime.request

        def request(query):
            reply = original(query)
            if len(runtime.requests) == 3:
                self.assertEqual(query.sequence, runtime.requests[1].sequence + 1)
                return replace(reply, request=runtime.requests[1], value="created")
            return reply

        runtime.request = request
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertNotIn("removed", runtime.calls)

    def test_control_budget_is_separate_from_payload(self):
        runtime = self.runtime(drain=(65536, 1))
        runtime.control.update(drain=8000, reaped=192)
        self.assertEqual(model.supervise(runtime), "drain")
        self.assertEqual(runtime.calls[-1], "removed")
        self.assertFalse(runtime.quarantined)
        runtime = self.runtime()
        runtime.control.update(drain=8000, reaped=193)
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertTrue(runtime.quarantined)

    def deadline_drain(self, reaped_bytes):
        runtime = self.runtime()
        runtime.control.update(members=8191, drain=1, reaped=reaped_bytes)
        original = runtime.request

        def request(query):
            reply = original(query)
            if query.action == "drain":
                # Deliver the frame itself, not a transport timeout.
                runtime.now = 50000
                return replace(reply, at_ms=runtime.now)
            return reply

        runtime.request = request
        return runtime

    def test_deadline_reply_at_control_limit_allows_proven_cleanup(self):
        runtime = self.deadline_drain(reaped_bytes=0)
        self.assertEqual(model.supervise(runtime), "timeout")
        self.assertIn("cancel", runtime.calls)
        self.assertEqual(runtime.calls[-1], "removed")
        self.assertFalse(runtime.quarantined)

    def test_deadline_reply_counts_toward_cleanup_control_overflow(self):
        runtime = self.deadline_drain(reaped_bytes=1)
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertEqual(runtime.calls[-1], "reaped")
        self.assertTrue(runtime.quarantined)
        calls = runtime.calls.copy()
        self.assertEqual(model.supervise(runtime), "quarantined")
        self.assertEqual(runtime.calls, calls)

    def test_control_overflow_during_work_cannot_reset_at_cleanup(self):
        runtime = self.runtime()
        runtime.control.update(members=8192, drain=1)
        self.assertEqual(model.supervise(runtime), "cleanup")
        self.assertTrue(runtime.quarantined)
        self.assertNotIn("read_artifact", runtime.calls)

    def test_artifact_is_bound_to_surviving_init_and_descriptor(self):
        for field, changes in [
            ("artifact_size", dict(reader=10)), ("artifact_size", dict(descriptor=object())),
            ("read_artifact", dict(reader=20)), ("read_artifact", dict(descriptor=object())),
            ("read_artifact", dict(eof=False)),
        ]:
            with self.subTest(field=field, changes=changes):
                runtime = self.runtime(**{field: lambda run: replace(
                    artifact(run, 200), **changes)})
                self.assertEqual(model.supervise(runtime), field)
                if field == "artifact_size":
                    self.assertNotIn("read_artifact", runtime.calls)

    def test_incomplete_prefix_and_prestaged_oversize_skip_reader(self):
        cap = 4 * 1024 * 1024
        for size, expected, complete in [(cap, cap + 1, False), (cap, cap, False),
                                         (cap, cap - 1, True), (cap + 1, cap + 1, True)]:
            runtime = self.runtime(artifact_size=lambda run: replace(
                artifact(run, size), expected=expected, complete=complete))
            self.assertEqual(model.supervise(runtime), "artifact_size")
            self.assertNotIn("read_artifact", runtime.calls)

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
                self.assertEqual(runtime.deadlines["removed"], 60000)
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

    def test_final_removal_deadline(self):
        for instant, result in [(59999, "simulated"), (60000, "cleanup"), (60001, "cleanup")]:
            with self.subTest(instant=instant):
                runtime = self.runtime()
                original = runtime.request

                def request(*args):
                    reply = original(*args)
                    if runtime.calls[-1] == "removed":
                        self.assertLess(runtime.now, instant)
                        return replace(reply, at_ms=instant)
                    return reply

                runtime.request = request
                self.assertEqual(model.supervise(runtime), result)
                self.assertEqual(runtime.calls[-1], "removed")

    def test_late_or_regressing_clock_is_rejected(self):
        for instant in [0, 50000]:
            runtime = self.runtime()
            original = runtime.request

            def request(query):
                action = query.action
                reply = original(query)
                return replace(reply, at_ms=instant) if action == "drain" else reply

            runtime.request = request
            self.assertNotEqual(model.supervise(runtime), "simulated")

    def test_cleanup_evidence_is_independent_and_required(self):
        for action in ["leaf_present", "exited", "reaped", "init_wait", "empty",
                       "handles_closed", "unmounted", "scratch_removed", "removed"]:
            with self.subTest(action=action):
                runtime = self.runtime(**{action: False})
                self.assertEqual(model.supervise(runtime), "cleanup")
        runtime = self.runtime(drain=ConnectionError(), cancel=ConnectionError())
        self.assertEqual(model.supervise(runtime), "cleanup")

    def test_init_and_child_waits_are_not_interchangeable(self):
        for changes in [dict(exited=(10, 20, 21)), dict(init_wait=10),
                        dict(init_wait=True), dict(reaped=(1, 10, 20, 21))]:
            runtime = self.runtime(**changes)
            self.assertEqual(model.supervise(runtime), "cleanup")
            self.assertTrue(runtime.quarantined)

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
