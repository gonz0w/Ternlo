"""Local multi-gateway sensor client. PUT transport errors require reconciliation."""

import http.client
import json
import threading
from time import monotonic as clock


class Session:
    """One authorization identity, per-thread HTTPS pools and shared per-sensor sequence floors."""

    def __init__(self, token, context):
        self.token = token
        self.context = context
        self.local = threading.local()
        self.cooldown = {}
        self.water = {}
        self.lock = threading.Lock()

    def latest(self, sensor, minimum=0, primary=False, start=0):
        return self.exchange(sensor, start, minimum=minimum, primary=primary)

    def put(self, sensor, sequence, tenths, start=0):
        return self.exchange(sensor, start, seq=sequence, tenths=tenths, primary=True)

    def exchange(self, sensor, k, minimum=0, primary=False, seq=None, tenths=None):
        if type(sensor) is not int or type(minimum) is not int:
            raise ValueError("integer sensor and sequence required")
        write = seq is not None
        if write and (type(seq) is not int or type(tenths) is not int):
            raise ValueError("integer reading required")
        begin = clock()
        row = None
        with self.lock:
            minimum = max(minimum, self.water.get(sensor, 0))
        deadline = begin + (3 if write else 1)
        url = f"/sensors/{sensor}/" + (f"readings/{seq}" if write else "latest")
        headers = {"Authorization": "Bearer " + self.token}
        if primary:
            headers["X-Consistency"] = "primary"
        body = None
        if write:
            headers["Content-Type"] = "application/json"
            body = json.dumps(dict(sequence=seq, tenths=tenths))
        errors = []
        connections = self.local.__dict__
        code = "deadline"
        targets = sorted(
            [1 + (k + off) % 3 for off in range(3)], key=lambda i: self.cooldown.get(i, 0) > begin
        )
        # A gateway may have closed a pooled TLS connection while this
        # thread was idle. Give safe GETs one fresh sweep under the same
        # absolute deadline. Never send a PUT a second time.
        for attempt, i in enumerate(targets if write else targets * 2):
            if attempt == len(targets):
                for conn in connections.values():
                    conn.close()
                connections.clear()
            left = deadline - clock()
            if left <= 0:
                break
            timeout = min(left, 2.9 if write else 0.28)
            try:
                if i not in connections:
                    connections[i] = http.client.HTTPSConnection(
                        "127.0.0.1", 21000 + i, context=self.context, timeout=timeout
                    )
                c = connections[i]
                c.timeout = timeout
                if c.sock:
                    c.sock.settimeout(timeout)
                c.request("PUT" if write else "GET", url, body, headers)
                r = c.getresponse()
                raw = r.read()
                code = str(r.status)
                if write and r.status == 204:
                    with self.lock:
                        self.water[sensor] = max(self.water.get(sensor, 0), seq)
                    return code, None, errors
                if r.status == (201 if write else 200):
                    row = json.loads(raw)
                    if not (
                        row["sensor"] == sensor
                        and (not write or row["tenths"] == tenths)
                        and row["alert"] == (row["tenths"] >= 300)
                        and (not write or row["sequence"] == seq)
                        and r.getheader("X-Consistency")
                        == ("primary" if primary else "local-replica")
                    ):
                        code = "invalid"
                    elif row["sequence"] < minimum and not write:
                        code = "stale"
                    elif clock() > deadline:
                        code = "deadline"
                    else:
                        with self.lock:
                            self.water[sensor] = max(self.water.get(sensor, 0), row["sequence"])
                        return code, row, errors
            except (OSError, http.client.HTTPException, ValueError, KeyError) as e:
                code = type(e).__name__
                self.cooldown[i] = clock() + 2
                if i in connections:
                    connections.pop(i).close()
            errors.append(code)
            if write or code in ("400", "401", "403", "invalid", "deadline"):
                break
        return code, None, errors
