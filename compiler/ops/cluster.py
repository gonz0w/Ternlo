"""M13 loopback operator. Separate PostgreSQL, secrets, releases and process group from M12."""
import asyncio
import fcntl
import hashlib
import itertools
import json
import os
from pathlib import Path
import secrets
import shutil
import signal
import ssl
import subprocess as sp
import sys
import time
import fleet as f

HOME = f.HOME = f.BASE / "_build/m13"
STATE = f.STATE = HOME / "state"
KEYS = f.KEYS = STATE / "secrets"
f.ACTIVE = STATE / "active.json"
f.PSQL[f.PSQL.index("-h")+1] = str(STATE)
f.SOURCES = {"a": HOME/"previous", "b": HOME/"app"}
FRONT = f.FRONT = 19553
STATUS = STATE / "status.json"
DESIRED = STATE / "desired.json"
STOP = STATE / "stop"
IDS = (1,2,3)
RECIPE = f.BASE.parent / "examples/cluster"


def write(file, obj):
    f.atomic(file, json.dumps(obj))


def read(file):
    return json.loads(file.read_text())


def stage():
    base = f.BASE.parent/"examples/rest-packages"
    for slot, src in f.SOURCES.items():
        if not src.exists():
            shutil.copytree(RECIPE/"src", src/"src")
            shutil.copyfile(base/"src/tests.ternlo", src/"src/tests.ternlo")
            for folder in ["packages","sql"]:
                shutil.copytree(base/folder, src/folder)
            shutil.copyfile(base/"web.json", src/"web.json")
            shutil.copyfile(RECIPE/"ternlo.json",src/"ternlo.json")
            if slot=="a":
                manifest=src/"ternlo.json"
                manifest.write_text(manifest.read_text().replace("1.2.1","1.2.0"))
                shard=src/"src/shard.ternlo"
                shard.write_text(shard.read_text().replace(
                    "        let count = if decisions == 4294967295 { 0 } else { decisions + 1 }\n",""
                ).replace("300, count)", "300, decisions + 1)"))
        wanted=(RECIPE/("previous.approved" if slot=="a" else "ternlo.approved")).read_text().strip()
        for args in (["resolve",src],["approve",src,wanted]):
            sp.run([f.BASE/"bin/ternlo","pkg",*args],check=True)
        if not (HOME/slot).exists():
            sp.run([f.BASE/"bin/ternlo","release",src,HOME/slot],check=True)
        f.verify(slot)


def setup():
    f.setup()
    f.verify("b")
    f.migrate(HOME/"b/sql/migrations", True)
    f.sql("ALTER ROLE ternlo_app CONNECTION LIMIT 24;")
    if (STATE/"pins.json").exists():
        return

    def cert(*args):
        sp.run(["openssl",*args],cwd=STATE,check=True,stderr=sp.DEVNULL)

    common=["-newkey","ec","-pkeyopt","ec_paramgen_curve:prime256v1","-nodes"]
    cert("req","-x509",*common,"-keyout","mesh-ca.key","-out","mesh-ca.pem","-days","31",
         "-subj","/CN=Ternlo private membership","-addext","basicConstraints=critical,CA:TRUE",
         "-addext","keyUsage=critical,keyCertSign,cRLSign")
    f.atomic(STATE/"peer.ext","subjectAltName=DNS:localhost,IP:127.0.0.1\n"
             "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
             "extendedKeyUsage=clientAuth,serverAuth")
    pins={}
    for i in IDS:
        name=f"peer{FRONT+i}"
        cert("req","-new",*common,"-keyout",name+".key","-out",name+".csr","-subj",f"/CN=node-{i}")
        cert("x509","-req","-in",name+".csr","-CA","mesh-ca.pem","-CAkey","mesh-ca.key",
             "-CAcreateserial","-days","30","-out",name+".pem","-extfile","peer.ext")
        der=ssl.PEM_cert_to_DER_cert((STATE/(name+".pem")).read_text())
        pins[i]=hashlib.sha256(der).hexdigest()
    write(STATE/"pins.json",pins)


def status():
    if STATUS.exists():
        s=read(STATUS)
        if time.time()-s["updated"]<2:
            return s
    return {"ready":[],"members":{},"slots":{}}


def wait(test,seconds=18):
    deadline=time.monotonic()+seconds
    while time.monotonic()<deadline:
        state=status()
        if test(state):
            return state
        time.sleep(.025)
    raise RuntimeError("cluster transition timed out "+str(status()))


def full(s,n):
    return len(s["ready"])==n and all(len(m["live"])==n for m in s["members"].values())


def fingerprint(slot):
    root=HOME/slot
    inventory=(root/"SHA256SUMS").read_bytes()
    for line in inventory.decode().splitlines():
        digest,name=line.split("  ",1)
        file=root/name
        if file.is_symlink() or hashlib.sha256(file.read_bytes()).hexdigest()!=digest:
            raise RuntimeError("changed release file "+name)
    return hashlib.sha256(inventory).hexdigest()


class Supervisor:
    def __init__(self, config):
        self.generation=config["generation"]
        self.ids=list(range(1,config["nodes"]+1))
        self.pins={slot:fingerprint(slot) for slot in f.SOURCES}
        self.children={}
        self.slots={}
        self.ready=[]
        self.members={}
        self.next=itertools.count()
        self.admitted={i:0 for i in self.ids}
        self.failures={i:[] for i in self.ids}
        self.after={i:0 for i in self.ids}
        self.health={}

    def event(self,event,i,**kw):
        print(json.dumps(dict(event=event,node=i,at=time.time(),**kw)),flush=True)

    def launch(self,i,slot):
        if fingerprint(slot)!=self.pins[slot]:
            raise RuntimeError("unverified replacement release")
        with (STATE/f"node{i}.jsonl").open("ab") as out:
            p=sp.Popen([HOME/slot/"bin/service","deploy",STATE,str(FRONT+i)],
                       stdin=sp.DEVNULL,stdout=out,stderr=out)
        self.children[i]=p
        self.slots[i]=slot
        self.event("launch",i,pid=p.pid,slot=slot)

    async def drain(self,i):
        p=self.children[i]
        if i in self.ready:
            self.ready.remove(i)
        self.health.pop(i,None)
        self.members.pop(i,None)
        self.event("drain",i,pid=p.pid)
        # Stop routing first. Give already accepted connections time to reach TLS.
        withdrawn=STATE/f"withdraw.{i}"
        withdrawn.touch()
        await asyncio.sleep(.45)
        if p.poll() is None:
            (STATE/f"drain.{p.pid}").touch()
            await asyncio.to_thread(p.wait,12)
        withdrawn.unlink(missing_ok=True)
        self.children.pop(i)
        self.slots.pop(i)
        self.event("drained",i,code=p.returncode)

    async def proxy(self,r,w):
        if not self.ready:
            w.close()
            return
        i=self.ready[next(self.next)%len(self.ready)]
        self.admitted[i]+=1
        await f.forward(r,w,FRONT+i)

    async def tick(self):
        desired=read(DESIRED)
        for i in self.ids:
            p=self.children.get(i)
            now=time.monotonic()
            if p and p.poll() is not None:
                self.event("lost",i,pid=p.pid,code=p.returncode)
                self.failures[i]=[t for t in self.failures[i] if now-t<60]+[now]
                self.after[i]=now+min(8,0.75*2**min(len(self.failures[i])-1,4))
                self.children.pop(i)
                self.health.pop(i,None)
                self.members.pop(i,None)
                self.slots.pop(i)
                p=None
            if not p and now>=self.after[i]:
                if len(self.failures[i])>=4 and now-self.failures[i][-4]<60:
                    continue
                self.launch(i,desired[str(i)])
            elif p and self.slots[i]!=desired[str(i)]:
                await self.drain(i)
                return
            elif p and (STATE/f"crash.{i}").exists():
                (STATE/f"crash.{i}").unlink()
                self.event("fault",i,pid=p.pid)
                p.kill()
        live=[]
        for i,p in self.children.items():
            path=STATE/f"members.{i}"
            if not path.exists():
                continue
            info=read(path)
            if info["pid"]!=p.pid or info["generation"]!=self.generation:
                continue
            self.members[i]=info
            if not info["quorum"] or time.time()-info["time_ms"]/1000>.7:
                continue
            if time.monotonic()-self.health.get(i,0)>.8:
                if not await asyncio.to_thread(f.ready,FRONT+i):
                    continue
                self.health[i]=time.monotonic()
            live.append(i)
        self.ready=sorted(live)
        write(STATUS,dict(updated=time.time(),ready=self.ready,slots=self.slots,members=self.members,
                          admitted=self.admitted,supervisor=os.getpid(),generation=self.generation))

    async def run(self):
        async with await asyncio.start_server(self.proxy,"127.0.0.1",FRONT,backlog=128):
            try:
                while not STOP.exists():
                    await self.tick()
                    await asyncio.sleep(.04)
            finally:
                await asyncio.gather(*(self.drain(i) for i in list(self.children)))
                STATUS.unlink(missing_ok=True)
                STOP.unlink(missing_ok=True)


def start(n,slot):
    if n not in IDS or slot not in f.SOURCES or status().get("supervisor"):
        raise RuntimeError("expected stopped cluster, 1..3 nodes and slot a or b")
    for name in f.SOURCES:
        f.verify(name)
    for i in IDS:
        for marker in ["crash","isolate","withdraw"]:
            (STATE/f"{marker}.{i}").unlink(missing_ok=True)
    STOP.unlink(missing_ok=True)
    write(STATE/"mesh.json",dict(nodes=n,generation=secrets.randbits(62)+1,pins=read(STATE/"pins.json")))
    write(DESIRED,{i:slot for i in range(1,n+1)})
    write(f.ACTIVE,dict(slot=slot,nodes=n,port=FRONT))
    with (STATE/"operator.jsonl").open("ab") as out:
        p=sp.Popen([sys.executable,__file__,"serve"],stdin=sp.DEVNULL,
                   stdout=out,stderr=out,start_new_session=True)
    def started(s):
        if p.poll() is not None:
            raise RuntimeError("supervisor exited")
        return full(s,n)
    print(wait(started),flush=True)


def stop():
    if status().get("supervisor"):
        STOP.touch()
        wait(lambda s:not STOP.exists(),25)


def roll(slot):
    if slot not in f.SOURCES or not full(status(),3):
        raise RuntimeError("rolling updates need three healthy nodes")
    f.verify(slot)
    wanted=read(DESIRED)
    for i in wanted:
        old=wanted[i]
        if old==slot:
            continue
        wanted[i]=slot
        write(DESIRED,wanted)
        try:
            wait(lambda s: full(s,3) and s["slots"].get(i)==slot)
        except RuntimeError:
            wanted[i]=old
            write(DESIRED,wanted)
            raise
    write(f.ACTIVE,dict(slot=slot,nodes=3,port=FRONT))


def main(args):
    os.umask(0o077)
    HOME.mkdir(exist_ok=True,parents=True)
    if args==["serve"]:
        return asyncio.run(Supervisor(read(STATE/"mesh.json")).run())
    if args==["status"]:
        return print(json.dumps(status(),indent=2))
    with (HOME/"control.lock").open("a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        match args:
            case ["stage"]: stage()
            case ["setup"]: setup()
            case ["start",n,slot]: start(int(n),slot)
            case ["stop"]: stop()
            case ["shutdown"]: stop(); f.pg(False)
            case ["roll",slot]: roll(slot)
            case _: raise SystemExit("stage | setup | start N a|b | status | roll a|b | stop | shutdown")


if __name__=="__main__":
    main(sys.argv[1:])
