"""Local deployment acceptance. Run on the dedicated M12 state only, outside the load test."""
import concurrent.futures
import json
import os
import subprocess as sp
import sys
import tempfile
import threading
import time
import fleet as f


def require(value, label):
    if not value:
        raise RuntimeError(label)


def exercise():
    os.umask(0o077)
    require(f.sql("SHOW data_directory;")==str(f.STATE/"pg"),"wrong cluster")
    require(f.active()["slot"]=="blue" and f.ready(f.FRONT),"start blue first")
    f.main(["plan","green"])
    f.main(["migrate","green"])
    # A deliberately invalid DDL statement must undo its earlier statements and receipt.
    with tempfile.TemporaryDirectory() as tmp:
        d=f.Path(tmp)
        for file in (f.HOME/"green/sql/migrations").glob("*.sql"):
            (d/file.name).write_bytes(file.read_bytes())
        (d/"003_fault.sql").write_text("CREATE TABLE public.m12_rollback(id int);\nSELECT 1/0;")
        try:
            f.migrate(d,True)
        except sp.CalledProcessError:
            pass
        else:
            raise RuntimeError("failed migration was accepted")
        require(f.sql("SELECT to_regclass('public.m12_rollback') IS NULL;")=="t","DDL was not rolled back")
        require(f.sql("SELECT count(*) FROM ternlo_migrations;")=="2","migration receipt drift")
    runtime=f.STATE/"runtime.json"
    saved=runtime.read_text()
    reader=(f.KEYS/"reader.token").read_text().strip()
    writer=(f.KEYS/"writer.token").read_text().strip()
    for change in [{"unknown":1},{"workers":0}]:
        try:
            f.atomic(runtime,json.dumps(change))
            f.launch("green",f.PORTS[1])
            raise ValueError("bad runtime settings allowed")
        except RuntimeError as exc:
            require("failed to start" in str(exc),"unexpected startup failure")
        finally:
            f.atomic(runtime,saved.strip())
    secret=f.KEYS/"reader.token"
    try:
        secret.chmod(0o644)
        f.launch("green",f.PORTS[1])
        raise ValueError("unsafe token permissions allowed")
    except RuntimeError as exc:
        require("failed to start" in str(exc),"unexpected startup failure")
    finally:
        secret.chmod(0o600)
    require(f.ready(f.FRONT),"active slot lost readiness")
    seed=int(f.sql("SELECT COALESCE(max(sequence),0)+1 FROM readings;"))
    body=dict(sequence=seed,tenths=seed%500)
    require(f.request(f"/sensors/7/readings/{seed}",token=writer,body=body)[0]==201,"seed")
    stop=threading.Event()

    def client():
        ctx=f.context()
        n=0
        while not stop.is_set():
            code,data=f.request("/sensors/7/latest",token=writer,ctx=ctx)
            require(code==200 and data["sequence"]==seed,"cutover read")
            n+=1
            time.sleep(.01)
        return n

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        checks=[pool.submit(client) for _ in range(2)]
        try:
            for target in ["green","blue","green"]:
                f.main(["switch",target])
                require(f.ready(f.FRONT) and f.active()["slot"]==target,"slot transition")
            f.main(["rotate"])
        finally:
            stop.set()
        count=sum(c.result() for c in checks)
        require(count>0,"missing cutover traffic")
        print("Successful reads during upgrade, rollback, re-upgrade and rotation",count)
    fresh=secret.read_text().strip()
    require(f.request("/sensors/7/latest",token=reader)[0]==401,"old credential accepted")
    require(f.request("/sensors/7/latest",token=fresh)[0]==200,"new credential rejected")
    require(f.request("/metrics",token=fresh)[0]==403,"metrics scope")
    require(f.request("/sensors/8/latest",token=fresh)[0]==403,"resource scope")
    # Stop the private cluster and verify fail-closed readiness, followed by recovery.
    try:
        f.pg(False)
        require(f.request("/ready")[0]==503,"database outage not detected")
    finally:
        f.pg(True)
    for _ in range(30):
        if f.ready(f.FRONT):
            break
        time.sleep(.1)
    require(f.ready(f.FRONT),"readiness recovery")
    trace=os.urandom(16).hex()
    parent=os.urandom(8).hex()
    require(f.request("/sensors/7/latest",token=fresh,
                      extra={"traceparent":f"00-{trace}-{parent}-01"})[0]==200,"trace request")
    time.sleep(.1)
    spans=[]
    for name in ["blue","green"]:
        with (f.STATE/(name+".jsonl")).open() as log:
            for line in log:
                require(all(secret not in line for secret in (reader,fresh,writer,"Bearer ","tenths")),"sensitive log")
                if trace in line:
                    spans.append(json.loads(line))
    http=next(s for s in spans if s["event"]=="http")
    require(http["parent"]==parent and any(s.get("operation")=="latest" and s["parent"]==http["span_id"]
                                         for s in spans),"broken span chain")
    print("Migration rollback, bad config, private files, rotation, scopes, DB restart, span chain and redaction passed")


if __name__=="__main__":
    exercise()
