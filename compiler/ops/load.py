"""Closed-loop end-to-end load including a fresh TLS connection per request."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
import math
import sys
import threading
import time
import fleet as f


def measure(seconds, concurrency, name, ports=None):
    who = f.active()
    token = (f.KEYS / "writer.token").read_text().strip()
    ctx = f.context()

    def request(path,body=None):
        return f.request(path,port=f.FRONT,token=token,ctx=ctx,body=body)

    def counts():
        return list(map(int,f.sql("SELECT (SELECT count(*) FROM readings),"
                                 "(SELECT count(*) FROM events);").split("|")))

    def metrics():
        totals=Counter()
        for port in ports or [f.FRONT]:
            code,data=f.request("/metrics",port,token,ctx=ctx)
            if code != 200:
                raise RuntimeError("metrics unavailable")
            totals.update(data)
        return totals

    # Every sensor has at least 50 rows before timing. Warm the TLS and query paths.
    base = int(f.sql("SELECT COALESCE(max(sequence),0) FROM readings;"))
    for n in range(1,51):
        for sensor in range(7,10):
            seq=base+n
            if request(f"/sensors/{sensor}/readings/{seq}",dict(sequence=seq,tenths=seq%500))[0]!=201:
                raise RuntimeError("seed failed")
    for i in range(90):
        if request(f"/sensors/{7+i%3}/latest")[0]!=200:
            raise RuntimeError("warmup failed")
    base+=50
    before=counts()
    first=metrics()
    barrier=threading.Barrier(concurrency+1)
    windows=Counter()

    def client(worker):
        samples=[]
        barrier.wait()
        index=0
        while (begin:=time.perf_counter()) < end:
            sensor=7+(worker+index)%3
            write=(worker+index)%5==0
            seq=base+1+worker+index*concurrency
            index+=1
            try:
                if write:
                    path=f"/sensors/{sensor}/readings/{seq}"
                    code,data=request(path,dict(sequence=seq,tenths=seq%500))
                    ok=code==201 and data==dict(sensor=sensor,sequence=seq,tenths=seq%500,alert=seq%500>=300)
                else:
                    code,data=request(f"/sensors/{sensor}/latest")
                    ok=(code==200 and data["sensor"]==sensor and data["sequence"]>=base
                        and data["tenths"]==data["sequence"]%500 and data["alert"]==(data["tenths"]>=300))
            except Exception as exc:
                code,ok=type(exc).__name__,False
            samples.append((begin-start,(time.perf_counter()-begin)*1000,str(code),write,ok))
        return samples

    with ThreadPoolExecutor(concurrency) as pool:
        futures=[pool.submit(client,i) for i in range(concurrency)]
        start=time.perf_counter()
        end=start+seconds
        barrier.wait()
        samples=[s for fut in futures for s in fut.result()]
        elapsed=time.perf_counter()-start
    last=metrics()
    after=counts()

    def stats(xs):
        xs=sorted(xs)
        if not xs:
            return {}
        return dict(n=len(xs),**{"p"+str(p):round(xs[math.ceil(p*len(xs)/100)-1],3)
                                 for p in [50,95,99,100]})

    for t,_,_,_,_ in samples:
        windows[int(t//10)]+=1
    good=[s for s in samples if s[4]]
    writes=sum(s[3] for s in good)
    delta=[y-x for x,y in zip(before,after)]
    report=dict(slot=who["slot"],seconds=round(elapsed,3),clients=concurrency,
                requests=len(samples),successful_per_second=round(len(good)/elapsed,2),
                statuses=dict(Counter(s[2] for s in samples)),failures=len(samples)-len(good),
                successful_ms=stats(s[1] for s in good),read_ms=stats(s[1] for s in good if not s[3]),
                write_ms=stats(s[1] for s in good if s[3]),committed_readings_events=delta,
                requests_per_10s=[windows[i] for i in sorted(windows)],
                memory_bytes=[first["memory_bytes"],last["memory_bytes"]],
                query_us_mean=round((last["query_us_total"]-first["query_us_total"])/max(1,last["queries"]-first["queries"]),2),
                postgres=f.sql("SHOW server_version;"),build=json.loads((f.HOME/who["slot"]/"ebin/packages.lock").read_text())["packages"]["sensor_api"]["version"])
    print(json.dumps(report),flush=True)
    (f.HOME/(name+".json")).write_text(json.dumps(report,indent=2)+"\n")
    if delta!=[writes,writes] or len(good)!=len(samples) or who!=f.active():
        raise RuntimeError("mismatched results, deployment changed or errors occurred")


if __name__=="__main__":
    measure(int(sys.argv[1]),int(sys.argv[2]),f.active()["slot"]+"-load")
