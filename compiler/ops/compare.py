"""Alternate slots against an identical read-only data set, directly over loopback TLS."""
import concurrent.futures
import json
import os
import statistics
import threading
import time
import fleet as f

os.umask(0o077)
ctx=f.context()
token=(f.KEYS/"writer.token").read_text().strip()


def run(port,seconds):
    def metrics():
        status,values=f.request("/metrics",port,token,ctx=ctx)
        if status!=200:
            raise RuntimeError("metrics failed")
        return values
    before=metrics()
    gate=threading.Barrier(9)

    def worker(n):
        results=[]
        gate.wait()
        # Pace each client to 25 requests/s to bound client-side TIME_WAIT sockets.
        due=start+n*0.005
        while due<end:
            time.sleep(max(0,due-time.perf_counter()))
            t=time.perf_counter()
            due+=0.04
            sensor=7+n%3
            code,data=f.request(f"/sensors/{sensor}/latest",port,token,ctx=ctx)
            if code!=200 or data!=expected[sensor]:
                raise RuntimeError("unexpected reading")
            results.append((time.perf_counter()-t)*1000)
            n+=1
        return results

    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        tasks=[pool.submit(worker,n) for n in range(8)]
        start=time.perf_counter()
        end=start+seconds-0.001
        gate.wait()
        values=[v for task in tasks for v in task.result()]
        elapsed=time.perf_counter()-start
    after=metrics()
    if after["queries"]-before.get("queries",0)!=len(values):
        raise RuntimeError("unexpected concurrent traffic")
    return dict(requests=len(values),rps=round(len(values)/elapsed,1),
                p95_ms=round(sorted(values)[int(len(values)*.95)],3),
                query_us=round((after["query_us_total"]-before.get("query_us_total",0))/len(values),1))


green=f.active()
if green["slot"]!="green":
    raise SystemExit("switch to green first")
expected={}
for row in f.sql("SELECT DISTINCT ON (sensor_id) sensor_id,sequence,tenths FROM public.readings "
                 "WHERE tenant_id=1 ORDER BY sensor_id,sequence DESC;").splitlines():
    sensor,seq,t=map(int,row.split("|"))
    expected[sensor]=dict(sensor=sensor,sequence=seq,tenths=t,alert=t>=300)
f.verify("blue")
blue=f.launch("blue",next(p for p in f.PORTS if p!=green["port"]))
try:
    slots={"blue":blue["port"],"green":green["port"]}
    for port in slots.values():
        run(port,2)
    samples=[]
    for name in ("blue","green","green","blue","green","blue","blue","green"):
        row=dict(slot=name,**run(slots[name],6))
        samples.append(row)
        print(row,flush=True)
    medians={s:{k:statistics.median(row[k] for row in samples if row["slot"]==s)
                for k in ("rps","p95_ms","query_us")} for s in slots}
    (f.HOME/"paired.json").write_text(json.dumps(dict(medians=medians,runs=samples),indent=2)+"\n")
    print(medians)
finally:
    f.drain(blue)
