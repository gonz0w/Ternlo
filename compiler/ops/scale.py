"""M13 fixed-client, increasing-replica test. Only for the dedicated M13 environment."""
import json
import os
import sys
import time
import cluster as c
import load


def sample(n, seconds, clients, prefix='scale'):
    initial=c.status()
    if not c.full(initial,n) or set(initial["slots"].values())!={"b"}:
        raise RuntimeError("expected a healthy b deployment")
    name=f"{prefix}-{n}"
    load.measure(seconds,clients,name,[c.FRONT+i for i in range(1,n+1)])
    time.sleep(.35)
    final=c.status()
    if not c.full(final,n):
        raise RuntimeError("lost quorum during run")
    data=c.read(c.HOME/(name+".json"))
    data["replicas"]=n
    data["by_node"]={}
    for node,last in final["members"].items():
        first=initial["members"][node]
        if last["pid"]!=first["pid"]:
            raise RuntimeError("unexpected restart")
        counts={k:last[k]-first[k] for k in ("local","remote","received")}
        counts["connections"]=final["admitted"][node]-initial["admitted"][node]
        data["by_node"][node]=counts
    if sum(row["remote"]-row["received"] for row in data["by_node"].values())!=0:
        raise RuntimeError("remote actor counts disagree")
    c.write(c.HOME/(name+".json"),data)


if __name__=="__main__":
    os.umask(0o077)
    seconds=int(sys.argv[1]) if len(sys.argv)>1 else 30
    clients=int(sys.argv[2]) if len(sys.argv)>2 else 8
    if "--per-node" in sys.argv:
        # Run the added-client series in descending order. Reuse the 1 x 8 baseline.
        sample(3,seconds,clients*3,"pressure")
        c.main(["stop"])
        try:
            c.main(["start","2","b"])
            sample(2,seconds,clients*2,"pressure")
        finally:
            c.main(["stop"])
            c.main(["start","3","b"])
    else:
        for n in (1,2,3):
            if n!=1:
                c.main(["stop"])
                c.main(["start",str(n),"b"])
            sample(n,seconds,clients)
    print("Scaling measurements passed")
