"""Build a Linux image from a verified release. Optional disposable PostgreSQL smoke test."""
import io
import json
import os
from pathlib import Path
import secrets
import subprocess as sp
import sys
import tarfile
import tempfile
import time
import fleet as f

IMAGE = "ternlo-sensor:1.1.0"
PG = "postgres@sha256:639ab7ceb90e13123085b741fb31ef493fba25463002f6da665352e7b534b652"
RELEASE = f.HOME / "green"


def docker(*args, data=None):
    return sp.check_output(["docker",*args],input=data,timeout=180).decode().strip()


def archive(entries):
    buffer = io.BytesIO()
    with tarfile.open(mode="w",fileobj=buffer) as tar:
        for name,data in sorted(entries.items()):
            info=tarfile.TarInfo(name)
            info.size=len(data)
            info.mode=0o644
            tar.addfile(info,io.BytesIO(data))
    return buffer.getvalue()


def build():
    f.verify("green")
    files={name:(f.BASE/"ops"/name).read_bytes() for name in ("Dockerfile","start.sh")}
    for part in ["ebin","sql"]:
        for path in (RELEASE/part).rglob("*"):
            if path.is_file():
                files[str(path.relative_to(RELEASE))]=path.read_bytes()
    files["web.json"]=(RELEASE/"web.json").read_bytes()
    docker("build","--network=none","-t",IMAGE,"-",data=archive(files))
    print(docker("image","inspect",IMAGE,"--format","{{.Id}}"),flush=True)


def inputs():
    # Independent short-lived test identity. Never use the host service's tokens.
    with tempfile.TemporaryDirectory() as tmp:
        def ssl(*cmd):
            sp.run(["openssl",*cmd],cwd=tmp,check=True,stderr=sp.DEVNULL)
        common=["-newkey","ec","-pkeyopt","ec_paramgen_curve:prime256v1","-nodes"]
        ssl("req","-x509",*common,"-keyout","ca.key","-out","ca.pem","-days","1",
            "-subj","/CN=Ephemeral CA","-addext","basicConstraints=critical,CA:TRUE",
            "-addext","keyUsage=critical,keyCertSign,cRLSign")
        ssl("req","-new",*common,"-keyout","server.key","-out","server.csr","-subj","/CN=localhost")
        (Path(tmp)/"server.ext").write_text("subjectAltName=DNS:localhost,IP:127.0.0.1\n"
            "extendedKeyUsage=serverAuth\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n")
        ssl("x509","-req","-in","server.csr","-CA","ca.pem","-CAkey","ca.key","-CAcreateserial",
            "-days","1","-out","server.pem","-extfile","server.ext")
        data={"secrets/"+name:(Path(tmp)/name).read_bytes() for name in ("server.key","server.pem","ca.pem")}
        data["secrets/reader.token"]=secrets.token_hex(32).encode()
        data["secrets/identities.json"]=json.dumps([dict(name="reader",tenant=1,resources=[7],permissions=["read"])]).encode()
        data["runtime.json"]=b"{}"
        return archive(data)


def smoke():
    suffix=secrets.token_hex(6)
    volume=docker("volume","create","ternlo-socket-"+suffix)
    pg=app=None
    try:
        pg=docker("run","-d","--network=none","-v",volume+":/var/run/postgresql",
                  "-e","POSTGRES_HOST_AUTH_METHOD=trust","--tmpfs","/var/lib/postgresql/data",
                  PG,"-c","listen_addresses=","-c","port=55439")
        for _ in range(100):
            if docker("exec",pg,"cat","/proc/1/comm")!="postgres":
                time.sleep(.1)
                continue
            if sp.run(["docker","exec",pg,"pg_isready","-p","55439","-U","postgres"],
                      stdout=sp.DEVNULL,stderr=sp.DEVNULL).returncode==0:
                break
            time.sleep(.1)
        migrations="\n".join(p.read_text() for p in sorted((RELEASE/"sql/migrations").glob("*.sql")))
        setup=("CREATE ROLE ternlo_app LOGIN; REVOKE CREATE ON SCHEMA public FROM PUBLIC;\n"+migrations+
               "\nINSERT INTO readings VALUES(1,7,42,310);")
        docker("exec","-i",pg,"psql","-p","55439","-U","postgres","-v","ON_ERROR_STOP=1",data=setup.encode())
        app=docker("create","-i","--network=none","--read-only","--cap-drop=ALL","--memory=384m",
                   "--pids-limit=128","--security-opt=no-new-privileges","--tmpfs","/tmp:rw,noexec,nosuid,size=16m",
                   "-v",volume+":/socket:ro",IMAGE)
        with sp.Popen(["docker","start","-ai",app],stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.STDOUT) as child:
            try:
                child.stdin.write(inputs())
                child.stdin.close()
                for _ in range(60):
                    logs=docker("logs",app)
                    if '"ready"' in logs:
                        break
                    if child.poll() is not None:
                        raise RuntimeError("container boot failed "+logs[-500:])
                    time.sleep(.1)
                result=json.loads(docker("exec",app,"erl","+S","2:2","-noshell","-noinput","-pa",
                     "/srv/ebin","-eval","ternlo_web:start().","-extra","probe","/tmp/run/secrets","19453"))
                if result["status"]!=200 or result["body"]!=dict(sensor=7,sequence=42,tenths=310,alert=True):
                    raise RuntimeError("container probe mismatch")
                print(json.dumps(result))
            finally:
                docker("stop","-t","12",app)
        if '"stopped"' not in docker("logs",app):
            raise RuntimeError("missing container drain acknowledgement")
        print("Container TLS, PostgreSQL and SIGTERM drain passed")
    finally:
        for cid in [app,pg]:
            if cid:
                docker("rm","-fv",cid)
        docker("volume","rm",volume)


if __name__=="__main__":
    build()
    if "--test" in sys.argv:
        smoke()
