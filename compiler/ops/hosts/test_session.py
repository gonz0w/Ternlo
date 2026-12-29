import json
import unittest
from unittest.mock import patch

from session import Session


class Response:
    def __init__(self, code, seq):
        self.status = code
        self.seq = seq

    def read(self):
        return json.dumps(dict(sensor=7, sequence=self.seq, tenths=12, alert=False)).encode()

    def getheader(self, name):
        return "local-replica"


class SessionTest(unittest.TestCase):
    @patch("session.http.client.HTTPSConnection")
    def test_watermark(self, connect):
        c = connect.return_value
        c.getresponse.side_effect = [Response(200, 9), Response(200, 7), Response(200, 10)]
        s = Session("example", None)
        self.assertEqual(s.latest(7)[1]["sequence"], 9)
        status, row, retries = s.latest(7)
        self.assertEqual((status, row["sequence"], retries), ("200", 10, ["stale"]))

    @patch("session.http.client.HTTPSConnection")
    def test_no_retry_on_denial_or_write(self, connect):
        c = connect.return_value
        c.getresponse.side_effect = [Response(403, None), TimeoutError()]
        s = Session("example", None)
        self.assertEqual(s.latest(7)[0], "403")
        self.assertEqual(s.put(7, 10, 12)[0], "TimeoutError")
        self.assertEqual(c.request.call_count, 2)

    @patch("session.http.client.HTTPSConnection")
    def test_primary_read(self, connect):
        c = connect.return_value
        r = Response(200, 7)
        r.getheader = lambda key: "primary"
        c.getresponse.return_value = r
        self.assertEqual(Session("example", None).latest(7, primary=True)[0], "200")
        self.assertEqual(c.request.call_args.args[3]["X-Consistency"], "primary")

    @patch("session.http.client.HTTPSConnection")
    def test_fresh_sweep_after_idle_connections_close(self, connect):
        c = connect.return_value
        c.getresponse.side_effect = [
            BrokenPipeError(),
            ConnectionRefusedError(),
            BrokenPipeError(),
            Response(200, 8),
        ]
        status, row, failures = Session("example", None).latest(7)
        self.assertEqual((status, row["sequence"], len(failures)), ("200", 8, 3))
        self.assertEqual(connect.call_count, 4)
