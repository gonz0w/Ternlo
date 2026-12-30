"""One private test schema, with the warehouse's existing DML privileges."""

from contextlib import contextmanager
from pathlib import Path
import secrets
import os
import subprocess
import tempfile

SQL = Path(__file__).resolve().parents[3] / "examples/durable/sql"


@contextmanager
def local_database():
    tools = Path(subprocess.check_output(["pg_config", "--bindir"], text=True).strip())
    with tempfile.TemporaryDirectory(dir="/tmp") as root:
        data = Path(root) / "pg"

        def pg(name, *args, sql=None):
            return subprocess.check_output(
                [tools / name, *args], input=sql, text=True, timeout=25
            ).strip()

        def query(sql):
            return pg("psql", "-XAtq", "-v", "ON_ERROR_STOP=1", "-h", root, "-p", "55439",
                      "-U", "ternlo_owner", "postgres", sql=sql)

        pg("initdb", "-D", data, "-U", "ternlo_owner", "--auth-local=trust",
           "--auth-host=reject", "--locale=C", "--encoding=UTF8")
        try:
            pg("pg_ctl", "-D", data, "-l", Path(root) / "server.log",
               "-o", f"-c listen_addresses='' -k {root} -p 55439", "-w", "start")
            query("CREATE ROLE ternlo_app LOGIN;")
            yield query, root + "/.s.PGSQL.55439"
        finally:
            if (data / "postmaster.pid").exists():
                pg("pg_ctl", "-D", data, "-m", "fast", "-w", "stop")


@contextmanager
def journal(query, receipt=None, admit=lambda: None):
    schema = "wh18_" + secrets.token_hex(6)
    prefix = f"SET LOCAL search_path TO {schema},pg_catalog;"
    ddl = (SQL / "001.sql").read_text()
    if receipt is not None:
        with os.fdopen(os.open(receipt, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as fp:
            print(schema, file=fp)
            fp.flush()
            os.fsync(fp.fileno())
    admit()
    try:
        query(f"""BEGIN; SET LOCAL lock_timeout='2s';
    CREATE SCHEMA {schema};
    {prefix}
    {ddl}
    REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA {schema} FROM PUBLIC;
    GRANT USAGE ON SCHEMA {schema} TO ternlo_app;
    GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA {schema} TO ternlo_app;
    GRANT SELECT ON ALL TABLES IN SCHEMA {schema} TO ternlo_app;
    GRANT INSERT ON events,receipts,commands,outbox,nodes TO ternlo_app;
    GRANT UPDATE ON commands,nodes,streams,snapshots,outbox TO ternlo_app;
    COMMIT;""")

    except Exception as error:
        raise RuntimeError("schema ownership unconfirmed, reconcile private receipt") from error

    def sql(statement):
        admit()
        return query(f"BEGIN; SET LOCAL lock_timeout='2s'; {prefix} {statement}; COMMIT;")

    try:
        yield schema, sql
    finally:
        query(f"BEGIN; SET LOCAL lock_timeout='2s'; DROP SCHEMA {schema} CASCADE; COMMIT;")
        if query(f"SELECT to_regnamespace('{schema}') IS NULL;") != "t":
            raise RuntimeError("warehouse schema cleanup failed")


def audit(sql):
    rows = sql("""SELECT depot, available, held, checkpoint, tail FROM recovered
                  ORDER BY depot""")
    if rows.splitlines() != ["1|83|0|9|0", "2|100|0|0|0", "3|107|0|0|1"]:
        raise ValueError("incorrect stock, holds or checkpoint positions")
    counts = sql("""SELECT count(*), count(r.key), count(o.key)
      FROM commands c
      LEFT JOIN receipts r ON r.key=c.key AND r.outcome=c.phase
      LEFT JOIN outbox o ON o.key=c.key AND o.delivered AND o.outcome=c.phase""")
    if counts != "8|8|8":
        raise ValueError("incomplete receipt or outbox")
    phases = sql("SELECT key,phase,worker FROM events ORDER BY key,phase").splitlines()
    expected = [f"{k}|debit|1" for k in range(1, 5)] + [
        "5|debit|2", "6|credit|3", "6|debit|2", "6|release|3", "7|debit|3", "7|refund|3"
    ]
    if phases != expected:
        raise ValueError("unexpected effects or takeover owner")
    if sql("""SELECT count(*) FROM streams s JOIN recovered r ON r.depot=s.id
              WHERE s.version<>r.checkpoint+r.tail OR r.available<>
              100+(SELECT coalesce(sum(delta),0) FROM events WHERE depot=s.id)
              OR r.held<>(SELECT coalesce(sum(hold_delta),0) FROM events WHERE depot=s.id)""") != "0":
        raise ValueError("cold journal disagrees with projection")
    return {"available": [83, 100, 107], "held": [0, 0, 0], "reserved": 10,
            "events": len(phases), "receipts": 8, "takeover_workers": [2, 3]}
