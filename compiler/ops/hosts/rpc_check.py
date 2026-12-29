"""Run the generic typed RPC adapter across two independent Linux kernels."""

import json
import shlex
import time

from vm import BASE, ROOT, ssh


def run():
    beam = BASE / "_build/dev/lib/ternlo/ebin/ternlo_rpc.beam"
    pins = json.loads((ROOT / "pins.json").read_text())
    args = "cd /srv/run && runuser -u service -- erl +S 2 -noinput -noshell -pa /srv/app/ebin /tmp -eval "

    def code(i, j):
        return f"""
        {{ok,_}}=application:ensure_all_started(ssl),
        {{ok,B}}=file:read_file("/srv/app/ebin/web.shard.ternlo.json"),
        C=ternlo_rpc:contract(json:decode(B),<<"ShardTree">>,<<"classifier">>,<<"Classify">>),
        T=#{{cert=>"peer{19553 + i}.pem",key=>"peer{19553 + i}.key",ca=>"mesh-ca.pem",
             peer=>binary:decode_hex(<<"{pins[str(j)]}">>)}},
        """

    for i in (1, 3):
        ssh(i, "install -m 644 /dev/stdin /tmp/ternlo_rpc.beam", beam.read_bytes())
    server = (
        code(3, 1)
        + """
        Host=ternlo_rt:open([supervisor,output]),
        {ok,{'Grants',Sup,_,_,_}}=ternlo_rt:grants(Host),
        {ok,Tree}='web.shard':boot(Sup),
        {ok,_}=ternlo_rpc:listen({10,14,0,3},19770,T,Tree,C),
        io:put_chars("ready"), timer:sleep(12000), halt()."""
    )
    from concurrent.futures import ThreadPoolExecutor

    with ThreadPoolExecutor(1) as pool:
        job = pool.submit(ssh, 3, args + shlex.quote(server), None, 20)
        time.sleep(1)
        client = (
            code(1, 3)
            + """
        Where={{10,14,0,3},19770},
        {ok,true}=ternlo_rpc:ask(Where,T,C,[8,20,300],ternlo_rt:deadline(2000)),
        {ok,false}=ternlo_rpc:ask(Where,T,C,[8,21,299],ternlo_rt:deadline(2000)),
        {ok,[false,true,false]}=ternlo_rpc:ask_many(Where,T,C,[[8,23,270],[8,24,310],[9,25,298]],ternlo_rt:deadline(2000)),
        {error,_}=ternlo_rpc:ask(Where,T#{peer=><<0:256>>},C,[8,22,300],ternlo_rt:deadline(2000)),
        io:put_chars("passed"),halt()."""
        )
        print(ssh(1, args + shlex.quote(client)), flush=True)
        assert job.result() == "ready"


if __name__ == "__main__":
    run()
