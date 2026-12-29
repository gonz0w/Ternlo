import subprocess
import sys
import unittest
from unittest.mock import call, patch

import discovery_check


class DiscoveryCheckTest(unittest.TestCase):
    @patch("deploy.healthy", return_value=True)
    @patch("discovery_check.ssh")
    @patch("discovery_check.ssh_argv")
    def test_listener_announces_readiness_without_second_ssh_connection(self, argv, ssh, healthy):
        def respond(i, command, *args, **kwargs):
            if "/ready" in command:
                raise subprocess.CalledProcessError(255, "ssh")
            return ""

        ssh.side_effect = respond
        argv.return_value = [sys.executable, "-c", "print('READY', flush=True)"]
        discovery_check.guests(b"bundle")
        self.assertEqual(sorted(c.args[0] for c in argv.call_args_list), [2, 3])
        self.assertEqual([c.args[0] for c in ssh.call_args_list], [1, 1, 2, 3])
        argv.return_value = [sys.executable, "-c", "print('wrong')"]
        ssh.reset_mock()
        with self.assertRaisesRegex(RuntimeError, "listener"):
            discovery_check.guests(b"bundle")
        self.assertEqual([c.args[0] for c in ssh.call_args_list], [1, 2, 3])

    @patch("deploy.healthy", side_effect=[True, True, True, True, False, True])
    @patch("discovery_check.ssh")
    @patch("discovery_check.ssh_argv")
    def test_checks_every_guest_after_cleanup_failure(self, argv, ssh, healthy):
        argv.return_value = [sys.executable, "-c", "print('READY', flush=True)"]

        def respond(i, command, *args, **kwargs):
            if command.startswith("test ! -e") and i == 1:
                raise subprocess.CalledProcessError(1, "ssh")
            return "ready"

        ssh.side_effect = respond
        with self.assertRaisesRegex(RuntimeError, "scratch 1, readiness 2"):
            discovery_check.guests(b"")
        checked = [c.args[0] for c in ssh.call_args_list if c.args[1].startswith("test ! -e")]
        self.assertEqual(checked, [1, 2, 3])
        self.assertEqual(healthy.call_args_list, [call(1), call(2), call(3)] * 2)


if __name__ == "__main__":
    unittest.main()
