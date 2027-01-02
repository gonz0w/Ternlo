import unittest
from solvers import CASES, classify, encode


class Controls(unittest.TestCase):
    def test_matrix(self):
        self.assertEqual(set(CASES), {"coverage", "pending", "replay"})
        for name in CASES:
            self.assertIn("(check-sat)", encode(name, False))
            self.assertIn("(get-value", encode(name, True))
            classify("unsat\n", name, False)
            classify(f"sat\n((w {CASES[name][0]}))\n", name, True)

    def test_unresolved(self):
        for response in ("", "unknown", "timeout", "sat", "sat\n((w 99))",
                         "unsat\n(error bad)", "unsat"):
            with self.assertRaises(ValueError):
                classify(response, "coverage", True)
        with self.assertRaises(ValueError):
            classify("sat", "pending", False)


if __name__ == "__main__":
    unittest.main()
