"""Distributed acceptance exercises on the dedicated three-node local deployment."""
import concurrent.futures
import json
import os
import socket
import ssl
import struct
import threading
import time
import cluster as c
from cluster import f
from recovery import require


def checks():
    before=c.status()
    require(c.full(before,3),"expected three healthy members")
    token=(c.KEYS/"writer.token").read_text().strip()
    reader=(c.KEYS/"reader.token").read_text().strip()
    ctx=f.context()
    path="/sensors/7/latest"

    # A trusted CA for the server does not grant the client membership.
    peer=ssl.create_default_context(cafile=str(c.STATE/"mesh-ca.pem"))
    with socket.create_connection(("127.0.0.1",19654),timeout=2) as sock:
        try:
            with peer.wrap_socket(sock,server_hostname="localhost") as link:
                link.sendall(struct.pack("!IBBQ",10,1,0,2,before["generation"]))
                require(not link.recv(128),"unauthenticated membership")
        except (ssl.SSLError,ConnectionResetError):
            pass

    seq=int(f.sql("SELECT COALESCE(max(sequence),0)+1 FROM readings;"))
    key=f"/sensors/7/readings/{seq}"
    data=dict(sequence=seq,tenths=seq%500)
    require(f.request(key,c.FRONT,reader,data,ctx)[0]==403,"authorization")
    trace=os.urandom(16).hex()
    parent=os.urandom(8).hex()
    logs=[c.STATE/f"node{i}.jsonl" for i in c.IDS]
    offsets=[p.stat().st_size for p in logs]
    # Tenant 1, sensor 7 maps to node 2 in this protocol.
    require(f.request(key,c.FRONT+1,token,data,ctx,
                      {"traceparent":f"00-{trace}-{parent}-01"})[0]==201,"remote classify")
    time.sleep(.2)
    spans={}
    for i,(log,pos) in enumerate(zip(logs,offsets),1):
        with log.open() as fp:
            fp.seek(pos)
            for line in fp:
                require(token not in line and reader not in line,"sensitive log")
                if trace in line:
                    msg=json.loads(line)
                    spans[msg["event"]]=(i,msg)
    http=spans["http"][1]
    rpc=spans["classify"][1]
    actor=spans["actor"][1]
    require(http["parent"]==parent and rpc["parent"]==http["span_id"] and
            actor["parent"]==rpc["span_id"] and rpc["owner"]==2 and
            spans["actor"][0]==2 and actor["source"]==1 and
            spans["query"][1]["parent"]==http["span_id"],"cross-VM trace")
    require(f.request(key,c.FRONT+2,token,data,ctx)[0]==204,"cross-node replay")
    require(f.request(key,c.FRONT+3,token,dict(data,tenths=-1),ctx)[0]==409,"conflict")

    marker=c.STATE/"isolate.2"
    t=time.monotonic()
    marker.touch()
    try:
        c.wait(lambda s:s["ready"]==[1,3] and s["members"]["2"]["live"]==[2] and
               s["members"]["1"]["live"]==s["members"]["3"]["live"]==[1,3])
        fenced=time.monotonic()-t
        seq+=1
        key=f"/sensors/7/readings/{seq}"
        body=dict(sequence=seq,tenths=seq%500)
        require(f.request(key,c.FRONT+2,token,body,ctx)[0]==503,"minority write")
        require(f.request(key,c.FRONT,token,body,ctx)[0]==201,"majority write")
    finally:
        marker.unlink(missing_ok=True)
    t=time.monotonic()
    c.wait(lambda s:c.full(s,3))
    healed=time.monotonic()-t
    require(f.request(key,c.FRONT+2,token,body,ctx)[0]==204,"healed replay")

    stop=threading.Event()
    def reads():
        n=0
        while not stop.is_set():
            status,value=f.request(path,c.FRONT,reader,ctx=ctx)
            require(status==200 and value["sequence"]==seq,"rolling read")
            n+=1
            time.sleep(.01)
        return n

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        probes=[pool.submit(reads) for _ in range(2)]
        try:
            c.main(["roll","a"])
            c.main(["roll","b"])
        finally:
            stop.set()
        count=sum(p.result() for p in probes)
    require(count>0 and c.full(c.status(),3),"rolling deployment")
    report=dict(trace=trace,actor_node=rpc["owner"],partition_ms=round(fenced*1000,2),
                healed_ms=round(healed*1000,2),minority=503,majority=201,
                replay=204,conflict=409,rolling_reads=count)
    print(json.dumps(report))
    c.write(c.HOME/"checks.json",report)


if __name__=="__main__":
    os.umask(0o077)
    checks()
