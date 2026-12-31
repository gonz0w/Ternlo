"""No guest, credentials or host service required."""
import unittest
from unittest.mock import Mock, call, patch

import maintenance as m


class Protocol(unittest.TestCase):
    def setUp(self):
        self.guest = Mock(spec=m.Guest)
        self.control = m.Maintenance(self.guest)

    def test_hold_is_local_reversible_and_boot_scoped(self):
        self.assertEqual(self.control.request("hold", 1000), "denied")
        self.assertEqual(self.control.request("poweroff", 0), "rejected")
        self.assertFalse(self.control.held)
        self.assertEqual(self.control.request("hold", 0), "held")
        self.assertTrue(self.control.held)
        self.assertEqual(self.control.request("cancel", 0), "running")
        self.assertFalse(self.control.held)
        self.assertEqual(self.control.request("hold", 0), "held")
        self.assertFalse(m.Maintenance(self.guest).held)

    def test_barriers(self):
        for verb, state in [("hold", "held"), ("drain", "drained"), ("router", "isolated"),
                            ("patroni", "detached"), ("database", "stopped"),
                            ("etcd", "ready")]:
            self.assertEqual(self.control.request(verb, 0), state)
            self.assertEqual(self.control.request(verb, 0), "rejected")
            self.assertTrue(self.control.held)
            if verb != "hold":
                self.assertEqual(self.control.request("cancel", 0), "rejected")
        self.guest.poweroff.side_effect = OSError("remount failed")
        self.assertEqual(self.control.request("poweroff", 0), "failed-poweroff")
        self.assertEqual(self.guest.method_calls, [
            call.hold(), call.drain(), call.router(), call.patroni(), call.database(), call.etcd(), call.poweroff()
        ])

    def test_failure_latches_without_retry_or_escalation(self):
        for step in ("drain", "router", "patroni", "database", "etcd"):
            guest = Mock(spec=m.Guest)
            control = m.Maintenance(guest)
            getattr(guest, step).side_effect = TimeoutError()
            for verb in ("hold", "drain", "router", "patroni", "database", "etcd"):
                control.request(verb, 0)
            for verb in ("cancel", step, "poweroff"):
                self.assertEqual(control.request(verb, 0), "rejected")
            self.assertEqual(control.request("status", 0), "failed-" + step)
            self.assertTrue(control.held)
            guest.poweroff.assert_not_called()
            getattr(guest, step).assert_called_once()


class Stages(unittest.TestCase):
    def setUp(self):
        self.children = {name: (Mock(), 0) for name in
                         ("api", "router", "patroni", "discover", "etcd")}
        for process, _ in self.children.values():
            process.poll.return_value = None
            process.wait.return_value = 0
        self.guest = m.Guest(self.children)

    def test_active_daemon_required_and_pause_must_be_boolean(self):
        self.guest.hold()
        with patch.object(m, "run", return_value='{"pause":"true"}'):
            with self.assertRaises(RuntimeError):
                self.guest.patroni()
        self.children["patroni"][0].send_signal.assert_not_called()
        self.children["etcd"][0].poll.return_value = 1
        with self.assertRaises(RuntimeError):
            self.guest.hold()

    def test_no_database_shutdown_with_clients_and_no_unclean_exit(self):
        with patch.object(m, "run", return_value="1") as run:
            with self.assertRaises(RuntimeError):
                self.guest.database()
            self.assertEqual(run.call_count, 1)
        with patch.object(m, "run", side_effect=["0", "", "Database cluster state: in production"]):
            with self.assertRaises(RuntimeError):
                self.guest.database()

    def test_router_waits_for_application_drain(self):
        self.guest.hold()
        with patch.object(m, "drain_web", side_effect=TimeoutError()):
            with self.assertRaises(TimeoutError):
                self.guest.drain()
        self.children["router"][0].send_signal.assert_not_called()

    def test_unexpected_death_blocks_etcd_stop(self):
        self.guest.hold()
        self.children["etcd"][0].poll.return_value = 1
        with self.assertRaises(RuntimeError):
            self.guest.etcd()

    def test_shutdown_never_uses_monitor_quit(self):
        from pathlib import Path
        import ast
        here = Path(__file__).parent
        tree = ast.parse((here / "vm.py").read_text())
        for node in ast.walk(tree):
            if isinstance(node, ast.If) and ast.unparse(node.test) == "action == 'shutdown'":
                self.assertNotIn("cut(", ast.unparse(node.body))
                break
        else:
            self.fail("missing safe shutdown command")

    def test_both_guest_builders_include_controller(self):
        from pathlib import Path
        for script in ("provision.py", "performance.py"):
            self.assertIn('"maintenance.py"', Path(__file__).with_name(script).read_text())


class Loop(unittest.TestCase):
    def test_failed_hold_reconciles_exit_consumed_by_poll(self):
        import agent
        children = {name: (Mock(returncode=None), 0) for name in
                    ("patroni", "router", "discover", "etcd")}
        for child, _ in children.values():
            child.poll.return_value = None
        dead = children["etcd"][0]

        def exited():
            dead.returncode = 1
            return 1

        dead.poll.side_effect = exited
        control = m.Maintenance(m.Guest(children))
        self.assertEqual(control.request("hold", 0), "unavailable")
        self.assertFalse(control.held)
        after = {}
        with patch.object(m.os, "waitpid", return_value=(0, 0)):
            agent.reap(children, after, {}, 20)
        self.assertNotIn("etcd", children)
        self.assertAlmostEqual(after["etcd"], 20.3)

    def test_hold_skips_launch_and_termination_and_cancel_restores_supervision(self):
        import agent
        processes = {}
        control = m.Maintenance(Mock(spec=m.Guest))
        control.request("hold", 0)
        with patch.object(agent, "supervise") as normal:
            agent.cycle(control, processes, {}, ["etcd"], 1)
            normal.assert_not_called()
            control.request("cancel", 0)
            agent.cycle(control, processes, {}, ["etcd"], 2)
            normal.assert_called_once_with(processes, {}, ["etcd"], 2)


class Integration(unittest.TestCase):
    @unittest.skipUnless(hasattr(m.socket, "SO_PEERCRED") and m.sys.platform == "linux", "guest OS")
    def test_socket_kernel_identity_and_bad_input(self):
        import tempfile
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp, patch.object(m, "ADDRESS", tmp + "/op"):
            c = m.Maintenance(Mock(spec=m.Guest))
            with m.listener() as s:
                self.assertEqual(m.os.stat(m.ADDRESS).st_mode & 0o777, 0o600)
                with m.socket.socket(m.socket.AF_UNIX, m.socket.SOCK_SEQPACKET) as client:
                    client.settimeout(1)
                    client.connect(m.ADDRESS)
                    client.sendall(b"hold")
                    m.poll(s, c)
                    self.assertEqual(client.recv(64), b"held" if m.os.getuid() == 0 else b"denied")
                before = c.state
                with m.socket.socket(m.socket.AF_UNIX, m.socket.SOCK_SEQPACKET) as client:
                    client.connect(m.ADDRESS)
                    client.sendall(bytes([255]))
                    m.poll(s, c)
                self.assertEqual(c.state, before)

    def test_web_marker_requires_clean_stop(self):
        import tempfile
        for events, ok in [(['stopped'], True), (['drain_timeout', 'stopped'], False), ([], False)]:
            with tempfile.TemporaryDirectory() as tmp:
                folder = m.Path(tmp)
                log = folder / "api.log"
                log.write_text('{"event":"stopped"}\n')
                def finish(timeout):
                    (folder / "run" / "drain.11").unlink()
                    with log.open("a") as fp:
                        for event in events:
                            print(m.json.dumps({"event": event}), file=fp)
                    return 0
                proc = Mock(pid=11)
                proc.wait.side_effect = finish
                (folder / "run").mkdir()
                with patch.object(m, "Path", side_effect=[folder, log]):
                    if ok:
                        m.drain_web("api", proc)
                    else:
                        with self.assertRaises(RuntimeError):
                            m.drain_web("api", proc)

    def test_shutdown_requires_readonly_and_no_children(self):
        with patch.object(m.os, "getpid", return_value=1), patch.object(m.os, "sync", create=True), \
             patch.object(m, "run") as run, patch.object(m.os, "statvfs") as stat, \
             patch.object(m.ctypes, "CDLL") as libc:
            stat.return_value.f_flag = 0
            for children in ({"api": None}, {}):
                with self.assertRaises(RuntimeError):
                    m.Guest(children).poweroff()
            libc.assert_not_called()
            run.assert_called_once_with("mount", "-n", "-o", "remount,ro", "/dev/vda", "/")
            stat.return_value.f_flag = m.os.ST_RDONLY
            with self.assertRaises(RuntimeError):
                m.Guest({}).poweroff()
            libc.return_value.reboot.assert_called_once_with(0x4321FEDC)

    def test_full_guest_sequence_uses_soft_stops(self):
        processes = {name: (Mock(), 0) for name in
                     ("api", "router", "read0", "read1", "capacity", "discover", "patroni", "etcd")}
        for child, _ in processes.values():
            child.poll.return_value = None
            child.wait.return_value = 0
        router = processes["router"][0]
        with patch.object(m, "drain_web") as web, patch.object(
            m, "run", side_effect=['{"pause":true}', "0", "", "Database cluster state: shut down in recovery"]
        ):
            g = m.Guest(processes)
            g.hold()
            g.drain()
            self.assertEqual([a.args[0] for a in web.call_args_list], ["api", "read1", "read0"])
            router.send_signal.assert_not_called()
            g.router()
            router.send_signal.assert_called_once_with(m.signal.SIGUSR1)
            g.patroni()
            g.database()
            g.etcd()
            self.assertFalse(processes)


if __name__ == "__main__":
    unittest.main()
