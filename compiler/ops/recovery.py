"""Crash one managed child and observe the public gateway under paced mixed load."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
import os
import sys
import threading
import time
import cluster as c
from cluster import f


def require(ok, label):
    if not ok:
        raise RuntimeError(label)


def exercise(node=2):
    require(node in c.IDS,"expected a managed node")
    survivors=[i for i in c.IDS if i!=node]
    before=c.status()
    require(c.full(before,3),"three healthy VMs required")
    old=before["members"][str(node)]["pid"]
    token=(c.KEYS/"writer.token").read_text().strip()
    ctx=f.context()
    # Allow a standalone recovery run on a freshly migrated deployment.
    base=int(f.sql("SELECT COALESCE(max(sequence),0) FROM readings;"))+1
    for sensor in range(7,10):
        if f.sql(f"SELECT count(*) FROM readings WHERE tenant_id=1 AND sensor_id={sensor};")=="0":
            code,_=f.request(f"/sensors/{sensor}/readings/{base}",c.FRONT,token,
                             dict(sequence=base,tenths=base%500),ctx)
            require(code==201,"seed failed")
            base+=1
    gate=threading.Barrier(9)
    stop=threading.Event()

    def traffic(i):
        gate.wait()
        step=0
        samples=[]
        due=start+i*.005
        while not stop.is_set():
            time.sleep(max(0,due-time.time()))
            due+=.04
            sensor=7+(i+step)%3
            seq=base+8*step+i
            write=(i+step)%5==0
            path=f"/sensors/{sensor}/"+(f"readings/{seq}" if write else "latest")
            t=time.time()
            try:
                code,body=f.request(path,c.FRONT,token,dict(sequence=seq,tenths=seq%500) if write else None,ctx)
                ok=code==(201 if write else 200) and body["sensor"]==sensor
                ok=ok and body["alert"]==(body["tenths"]>=300) and body["tenths"]==body["sequence"]%500
                ok=ok and (not write or body["sequence"]==seq)
            except Exception as e:
                code=type(e).__name__
                ok=False
            samples.append((t,time.time(),sensor,seq,write,str(code),ok))
            step+=1
        return samples

    offset=(c.STATE/"operator.jsonl").stat().st_size
    with ThreadPoolExecutor(8) as pool:
        futures=[pool.submit(traffic,i) for i in range(8)]
        start=time.time()
        gate.wait()
        try:
            time.sleep(2)
            (c.STATE/f"crash.{node}").touch()
            c.wait(lambda s:s["ready"]==survivors)
            removed=time.time()
            c.wait(lambda s:all(s["members"].get(i,{}).get("live")==survivors for i in map(str,survivors)))
            converged=time.time()
            final=c.wait(lambda s:c.full(s,3) and s["members"][str(node)]["pid"]!=old)
            rejoined=time.time()
            time.sleep(2)
        finally:
            stop.set()
        rows=sorted(row for fut in futures for row in fut.result())
    with (c.STATE/"operator.jsonl").open() as fp:
        fp.seek(offset)
        events=[json.loads(line) for line in fp if line.strip()]
    kill=next(e["at"] for e in events if e["event"]=="fault" and e["pid"]==old)
    lost=next(e["at"] for e in events if e["event"]=="lost" and e["pid"]==old)
    errors=[row for row in rows if not row[-1]]
    successes=[row for row in rows if row[-1] and row[0]>=kill]
    writes=[r for r in rows if r[4]]
    # Check the keys on PostgreSQL first. HTTP failure alone cannot tell us if a PUT committed.
    stored={tuple(map(int,row.split("|"))) for row in f.sql(
        f"SELECT sensor_id,sequence,tenths FROM readings WHERE tenant_id=1 AND sequence>={base};").splitlines()}
    retries=0
    committed_unknown=0
    for _,_,sensor,seq,_,code,ok in writes:
        found=(sensor,seq,seq%500) in stored
        require(not ok or found,"acknowledged write lost")
        if not ok:
            committed_unknown+=int(found)
            status,_=f.request(f"/sensors/{sensor}/readings/{seq}",c.FRONT,token,
                               dict(sequence=seq,tenths=seq%500),ctx)
            require(status==(204 if found else 201),"reconciliation failed")
            retries+=1
    total=f.sql(f"""SELECT count(*),count(alert),count(*) FILTER(WHERE alert IS DISTINCT FROM (tenths>=300))
                  FROM readings LEFT JOIN events USING(tenant_id,sensor_id,sequence)
                  WHERE tenant_id=1 AND sequence>={base};""")
    require(total==f"{len(writes)}|{len(writes)}|0","event reconciliation")
    ms=lambda t:round((t-kill)*1000,2)
    completions=sorted(r[1] for r in rows if r[-1])
    result=dict(rate_target=200,requests=len(rows),statuses=dict(Counter(r[5] for r in rows)),
                failures=len(errors),failed_puts=retries,committed_before_retry=committed_unknown,
                reconciled_writes=len(writes),lost_pid=old,replacement_pid=final["members"][str(node)]["pid"],
                detected_ms=ms(lost),removed_ms=ms(removed),survivors_agree_ms=ms(converged),
                all_ready_ms=ms(rejoined),first_success_ms=ms(min(r[1] for r in successes)),
                longest_success_gap_ms=round(1000*max(y-x for x,y in zip(completions,completions[1:])),2),
                successful_while_down=sum(kill<=r[0]<rejoined for r in successes))
    require(result["successful_while_down"]>0,"no requests completed during failover")
    require(all(r[-1] for r in rows if r[0]>=rejoined+.1),"errors after rejoin")
    result["node"]=node
    c.write(c.HOME/f"recovery-{node}.json",result)
    print(json.dumps(result))


if __name__=="__main__":
    os.umask(0o077)
    exercise(int(sys.argv[1]) if len(sys.argv)>1 else 2)
