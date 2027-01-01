import unittest

import build_phases as phases


class Phases(unittest.TestCase):
    def setUp(self):
        self.events = list(zip(("launch", "alias", "checked", "artifacts", "write", "written", "exit"),
                               (100, 120, 127, 129, 150, 153, 164)))

    def test_account_for_entire_process(self):
        self.assertEqual(phases.account(self.events), {
            "startup": 20, "mix": 7, "dispatch": 2, "artifacts": 21,
            "write": 3, "shutdown": 11,
        })

    def test_incomplete_or_invalid_observations(self):
        events = self.events
        for bad in (events[1:], events[:-1], events[:2] + events[3:],
                    events[:2] + events[1:], events[::-1],
                    [("unknown", 100)] + events[1:],
                    *[events[:-1] + [("exit", value)] for value in (152, 153, True, 164.5, None)]):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                phases.account(bad)

    def test_preserve_diagnostics_and_reject_bad_markers(self):
        prefix = b"@phase alias\n@phase checked\n@phase artifacts\n"
        message = b"E1001: expected Bool\n"
        self.assertEqual(phases.strip_markers(prefix + message, rejected=True), message)
        suffix = b"@phase write\n@phase written\n"
        self.assertEqual(phases.strip_markers(prefix + suffix), b"")
        for bad in (prefix, prefix + suffix * 2, suffix + prefix, prefix + b"@phase bad\n" + suffix):
            with self.assertRaises(ValueError):
                phases.strip_markers(bad)
        with self.assertRaises(ValueError):
            phases.strip_markers(prefix + suffix, rejected=True)


if __name__ == "__main__":
    unittest.main()
