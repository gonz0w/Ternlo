"""Publish locally, consume over loopback TLS, then rebuild offline. No external service."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import json
import os
import shutil
import ssl
import sys
import subprocess
import tempfile
import threading

compiler = Path(__file__).resolve().parents[2]
project = compiler.parent / "examples/rest-packages"
env = os.environ.copy()


def run(*args):
    result = subprocess.run([compiler / "bin/ternlo", *args], env=env,
                            capture_output=True, text=True, timeout=90)
    if result.returncode:
        raise RuntimeError(result.stderr[-1000:])
    return result.stdout.strip()


class Handler(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    registry = work / "registry"
    consumer = work / "consumer"
    consumer.mkdir()
    manifest = json.loads((project / "ternlo.json").read_text())
    pin = run("pkg", "keygen", work / "private")
    members = manifest.pop("workspace")
    for name in members:
        print(run("pkg", "publish", project, name, registry, work / "private/signing.key"), flush=True)
    manifest["publishers"] = dict.fromkeys(members, pin)
    for part in ("sql", "src"):
        shutil.copytree(project / part, consumer / part)
    shutil.copyfile(project / "web.json", consumer / "web.json")
    cert, key = work / "cert.pem", work / "tls.key"
    subprocess.run(["openssl", "req", "-newkey", "rsa:2048", "-nodes", "-x509",
                    "-days", "1", "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1",
                    "-keyout", key, "-out", cert], check=True, stderr=subprocess.DEVNULL)
    env.update(CURL_CA_BUNDLE=str(cert), NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
    with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=registry)) as server:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(cert, key)
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        manifest["registry"] = f"https://127.0.0.1:{server.server_port}"
        (consumer / "ternlo.json").write_text(json.dumps(manifest))
        review = run("pkg", "resolve", consumer)
        locked = json.loads((consumer / "ternlo.lock").read_text())["packages"]
        for name in members:
            item = locked[name]
            cached = consumer / ".ternlo" / (item["sha256"] + ".json")
            published = registry / name / (item["version"] + ".json")
            assert cached.read_bytes() == published.read_bytes()
        shutil.rmtree(consumer / ".ternlo")
        assert run("pkg", "fetch", consumer) == review
        server.shutdown()
        thread.join()
    run("pkg", "approve", consumer, review.split()[-1])
    run("pkg", "audit", consumer)
    subprocess.run([sys.executable, compiler/"test/tools/lsp.py", "--registry", consumer],
                   check=True, timeout=120)
    if "--vscode" in sys.argv:
        profile = work / "profile"
        subprocess.run(["code", "--verbose", f"--user-data-dir={profile}", f"--extensions-dir={profile}/extensions",
                        "--disable-workspace-trust", "--disable-telemetry", "--skip-welcome",
                        "--skip-release-notes", f"--extensionDevelopmentPath={compiler.parent}/editors/vscode",
                        f"--extensionTestsPath={compiler}/test/tools/vscode.js", consumer],
                       check=True, timeout=90, stdout=subprocess.DEVNULL, env=dict(env, TERNLO_PATH=str(compiler/"bin/ternlo")))
        logs = "".join(p.read_text() for p in profile.rglob("renderer.log"))
        assert "Ternlo package navigation and rename refusal passed" in logs
        assert "Ternlo VS Code REST checks passed" in logs
        print("VS Code registry navigation and rename refusal passed")
    run("docs", "--out", work/"docs", consumer)
    run("build", "--out", work/"beam", consumer)
    print(run("verify", consumer, work/"beam"))
    run("build", "--out", work/"workspace", project)
    beams = list((work/"beam").glob("web.*.beam"))
    assert len(beams) == 5
    for beam in beams:
        assert beam.read_bytes() == (work/"workspace"/beam.name).read_bytes()
    print(run("test", consumer))
    print("HTTPS registry, fresh fetch, offline build and workspace BEAM comparison passed")
