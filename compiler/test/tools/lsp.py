"""Exercise the real CLI transport, project overlays and byte/UTF-16 conversion."""
import json
from pathlib import Path
import subprocess
import sys
import shutil
import tempfile

compiler = Path(__file__).resolve().parents[2]
root = compiler.parent / ("examples/rest-packages" if "--packages" in sys.argv else "examples/rest")
registry = "--registry" in sys.argv
scratch = tempfile.TemporaryDirectory()
if registry:
    root = Path(sys.argv[sys.argv.index("--registry")+1]).resolve()
elif "--packages" in sys.argv:
    root = shutil.copytree(root, Path(scratch.name).resolve() / "project")
app = root / "src/app.ternlo"
text = app.read_text()
selection = ["--frontend", "ternlo"] if "--frontend" in sys.argv else []
proc = subprocess.Popen([compiler / "bin/ternlo", "lsp", *selection], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
document = {"uri": app.as_uri()}
sequence = 0
diagnostics = {}


def rpc(method, params, notify=False, reject=False):
    global sequence
    sequence += 1
    packet = {"jsonrpc": "2.0", "method": method, "params": params}
    if not notify:
        packet["id"] = sequence
    body = json.dumps(packet, ensure_ascii=False).encode()
    proc.stdin.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
    proc.stdin.flush()
    if notify:
        return
    while True:
        line = proc.stdout.readline()
        assert line.startswith(b"Content-Length: "), line
        size = int(line.split(b":")[1])
        assert proc.stdout.readline() == b"\r\n"
        response = json.loads(proc.stdout.read(size))
        if "method" in response:
            data = response["params"]
            diagnostics[data["uri"]] = data["diagnostics"]
            continue
        if reject:
            assert response["id"] == sequence and response["error"]["code"] == -32602, response
            return
        assert response["id"] == sequence and "error" not in response, response
        return response["result"]


def pos(src, target, length=0):
    before = src[:src.index(target)+length]
    return {"line": before.count("\n"), "character": len(before.split("\n")[-1].encode("utf-16-le"))//2}


def feature(method, **params):
    return rpc("textDocument/"+method, dict(textDocument=document, **params))


def refused(p, name):
    rpc("textDocument/rename", dict(textDocument=document, position=p, newName=name), reject=True)


def change(src, version):
    rpc("textDocument/didChange", {"textDocument": dict(document, version=version), "contentChanges": [{"text": src}]}, True)
    feature("documentSymbol")


try:
    caps = rpc("initialize", {"rootUri": root.as_uri(), "capabilities": {}})["capabilities"]
    assert caps["positionEncoding"] == "utf-16"
    rpc("initialized", {}, True)
    rpc("textDocument/didOpen", {"textDocument": dict(document, languageId="ternlo", version=1, text=text)}, True)
    p = pos(text, "validate.reading", 11)
    assert "body: Json" in feature("hover",position=p)["contents"]["value"]
    assert not diagnostics[app.as_uri()]
    assert feature("definition",position=p)["uri"].endswith("/validation.ternlo")
    assert feature("definition",position=pos(text,"sql.find",5))["uri"].endswith("/queries/find.sql")
    assert "List<(Int, Int)>" in feature("hover",position=pos(text,"sql.find",6))["contents"]["value"]
    refs = feature("references",position=p,context={"includeDeclaration":True})
    assert len(refs) >= 3, refs
    if "--packages" in sys.argv or registry:
        query = json.loads(subprocess.check_output(
            [compiler / "bin/ternlo", "query", root, "web.validation.reading"], timeout=60))
        symbol = query["symbol"]

        def location(item):
            uri = (root / item["path"]).as_uri()
            if registry and item["path"].startswith(".ternlo/"):
                uri = uri.replace("file:", "ternlo-pkg:", 1)
            return {"uri": uri, "range": item["range"]}

        dep = location(symbol["definition"])
        assert feature("definition", position=p) == dep
        hover = feature("hover", position=p)["contents"]["value"]
        assert symbol["id"] in hover and symbol["signature"] in hover, hover
        expected = [location(r) for r in query["references"]]
        assert len(refs) == len(expected)+1 and all(r in refs for r in expected)
        dependency = {"uri": dep["uri"]}
        if registry:
            source = rpc("ternlo/packageSource", dependency)
            assert "fn reading(" in source
            assert feature("prepareRename", position=p) is None
            refused(p, "parse_reading")
        else:
            source = (root / symbol["definition"]["path"]).read_text()
            refused(p, "field")
        rpc("textDocument/didOpen", {"textDocument": dict(dependency, version=1, text=source)}, True)
        back = rpc("textDocument/references", {"textDocument": dependency,
                   "position": dep["range"]["start"], "context": {"includeDeclaration": False}})
        assert len(back) == len(expected) and all(r in back for r in expected), back
        if not registry:
            valid = "\n" + source + "\npub pure fn extra(n: Int) -> Int { n }\n"
            for version, overlay in enumerate([valid, valid+"("], 2):
                rpc("textDocument/didChange", {"textDocument": dict(dependency, version=version),
                    "contentChanges": [{"text": overlay}]}, True)
                if version == 2:
                    assert feature("definition", position=p)["range"]["start"]["line"] == dep["range"]["start"]["line"]+1
                else:
                    items = feature("completion", position=pos(text, "validate.reading", 9))
                    assert "extra" in [c["label"] for c in items], items
                    assert feature("definition", position=p) is None
                    assert feature("hover", position=p) is None
                    assert feature("references", position=p, context={"includeDeclaration": True}) == []
                    assert feature("prepareRename", position=p) is None
                    refused(p, "parse_reading")
        rpc("textDocument/didClose", {"textDocument": dependency}, True)
        for file in ([next((root/".ternlo").glob("*.json"))] if registry else
                     [root/"ternlo.approved", root/"ternlo.lock"]):
            saved = file.read_bytes()
            try:
                file.unlink()
                assert feature("definition", position=p) is None
                assert not feature("completion", position=pos(text, "validate.reading", 9))
                refused(p, "parse_reading")
            finally:
                file.write_bytes(saved)
            rpc("workspace/didChangeWatchedFiles", {"changes": [{"uri":file.as_uri(),"type":1}]}, True)
            assert feature("definition", position=p) == dep
    if not registry:
        assert len(feature("rename",position=p,newName="parse_reading")["changes"]) >= 3
        assert feature("prepareRename",position=p)["placeholder"] == "reading"
    assert feature("semanticTokens/full")["data"]
    assert feature("formatting",options={}) == []
    loc = pos(text, "let inserted", 6)
    assert feature("prepareRename",position=loc)["placeholder"] == "inserted"
    assert len(feature("rename",position=loc,newName="created")["changes"][app.as_uri()]) == 2
    broken=text.replace("validate.reading","validate.readin")
    change(broken,2)
    errors=diagnostics[app.as_uri()]
    assert errors[0]["code"] == "E1004", errors
    actions=feature("codeAction",range=errors[0]["range"],context={"diagnostics":errors})
    assert actions[0]["title"]=="Change to reading", actions
    partial=text.replace("sql.find", "sql.")
    change(partial,3)
    assert "find" in [c["label"] for c in feature("completion",position=pos(partial,"sql.(",4))]
    uneven=text.replace("let rows = sql.history","let rows=sql.history")
    change(uneven,4)
    assert feature("formatting",options={})[0]["newText"]==text
    unicode_src=text.replace('let inserted = sql.store', 'let label_emoji = "🌿"\\n    let inserted = sql.store'.replace("\\n","\n"))
    unicode_src=unicode_src.replace('let label_emoji = "🌿"', 'let label_emoji = ("🌿", missing_value)')
    change(unicode_src,5)
    assert diagnostics[app.as_uri()][0]["range"]["start"]==pos(unicode_src,"missing_value")
    syntax = text.replace("let inserted = sql.store", 'let probe = ("🌿", 1 + )\n    let inserted = sql.store')
    change(syntax,6)
    failure = diagnostics[app.as_uri()][0]
    assert failure["code"] == "P1003", failure
    assert failure["range"]["start"] == pos(syntax, "1 + )", 4), failure
    change(text,7)
    assert diagnostics[app.as_uri()]==[]
    rpc("textDocument/didClose",{"textDocument":document},True)
    rpc("shutdown",{})
    rpc("exit",{},True)
    assert proc.wait(5)==0
    assert app.read_text()==text
    print("LSP passed on REST sources including SQL navigation, rename, quick fixes and UTF-16 offsets")
finally:
    if proc.poll() is None:
        proc.kill()
        proc.wait()
    scratch.cleanup()
