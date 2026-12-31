import io
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch
import tempfile
from pathlib import Path

import final as f
import score


def profile():
    return [dict(language=lang, workload=case, operations=n, allocated_words=0,
                 reductions=n, vm_collections=0)
            for case, n in score.WIDTHS.items() for lang in score.LANGS]


class Final(unittest.TestCase):
    def test_profile_is_complete_and_ordered(self):
        f.profile_check(profile())
        for key, value in [("language", "erlang"), ("workload", "cold"), ("operations", 0),
                           ("reductions", True), ("allocated_words", -1), ("vm_collections", -1)]:
            data = profile()
            data[0][key] = value
            with self.assertRaises(ValueError):
                f.profile_check(data)
        with self.assertRaises(ValueError):
            f.profile_check(profile()[:-1])

    def test_sensor_scope(self):
        self.assertEqual(list(f.SENSORS), ["alerts", "decode", "rpc1", "rpc8", "rpc32"])
        self.assertEqual(f.expression("original", 2, 3), "drift_driver:run(original,2,3)")
        self.assertEqual(f.expression("fresh", 1, 0), "drift_driver:run(fresh,1,0)")
        with self.assertRaises(ValueError):
            f.expression("mixed", 1, 0)

    def test_build_rotation(self):
        rows = [[lang, 50, 100] for n in range(5) for lang in f.order(n)]
        self.assertEqual([rows[i][0] for i in (0,3,6)], list(score.LANGS))
        f.build_check(rows)
        for i, bad in [(0, "erlang"), (1, -1), (2, 0)]:
            altered = [row[:] for row in rows]
            altered[0][i] = bad
            with self.assertRaises(ValueError):
                f.build_check(altered)

    def test_fail_closed(self):
        with self.assertRaises(ValueError):
            f.verify({})
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(f.campaign, "healthy", return_value=True), \
                patch.object(f.campaign, "ssh", side_effect=[TimeoutError(), "", "", ""]) as ssh:
            with self.assertRaises(TimeoutError):
                f.collect(b"fixture", Path(tmp)/"run", float("inf"))
            self.assertEqual(ssh.call_count, 4)
            self.assertEqual([c.args[0] for c in ssh.call_args_list], [1,1,2,3])


if __name__ == "__main__":
    unittest.main()
