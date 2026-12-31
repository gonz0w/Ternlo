-module(holdout_driver).
-export([run/3]).
-export([cases/0, work/0, check/3, round/2, sample/3]).

cases() ->
    Modules=['bench.sensor','Elixir.Sensor',sensor],
    {Rows,Expected}=holdout_inputs:batch(),
    Frames=holdout_inputs:frames(),
    [begin
        ok=holdout_inputs:check(M),
        {Sup,Worker}=sensor_service:start(M),
        C#{tree=>Sup,worker=>Worker,
           alerts=>fun()-> Expected=M:alerts(Rows) end,
           decode=>fun()-> lists:foreach(fun({B,R})->R=M:decode(B) end,Frames) end}
    end || {M,C} <- lists:zip(Modules,recovery_bench:cases(recovery_bench:languages()))].

work() -> [{alerts,256},{decode,2048},{rpc1,1},{rpc8,8},{rpc32,32},
           {cold,128},{snapshot,16384}].

rpc(K) -> K==rpc1 orelse K==rpc8 orelse K==rpc32.

check(C,K,N) ->
    case rpc(K) of
        true -> ok=sensor_service:batch(maps:get(worker,C),N,check);
        false -> ok=recovery_bench:repeat(1,maps:get(K,C))
    end.

timed(C,K,N,false) ->
    F=maps:get(K,C),
    Start=erlang:monotonic_time(nanosecond),
    ok=recovery_bench:repeat(N,F),
    Elapsed=erlang:monotonic_time(nanosecond)-Start,
    Width=case K of decode -> 8; _ -> 1 end,
    {Elapsed,N*Width,[]};
timed(C,_,Clients,true) ->
    {Elapsed,Tails}=sensor_service:batch(maps:get(worker,C),Clients,measure),
    {Elapsed,256,Tails}.

sample(C,K,N) ->
    Rpc=rpc(K),
    Pid=case Rpc of true -> maps:get(worker,C); false -> self() end,
    true=erlang:garbage_collect(Pid),
    {G,_,_}=erlang:statistics(garbage_collection),
    {reductions,R}=process_info(Pid,reductions),
    {Elapsed,Count,Tails}=timed(C,K,N,Rpc),
    {reductions,R1}=process_info(Pid,reductions),
    {memory,Bytes}=process_info(Pid,memory),
    {G1,_,_}=erlang:statistics(garbage_collection),
    [maps:get(language,C),K,Elapsed,Count,R1-R,Bytes,G1-G|Tails].

round(Cs,Offset) ->
    {Left,Right}=lists:split(Offset rem 3,Cs),
    [sample(C,K,N) || {K,N} <- work(), C <- Right++Left].

run(Id,Run,Mode) ->
    1=erlang:system_info(schedulers_online),
    Cs=cases(),
    try
        [check(C,K,N) || C <- Cs,{K,N} <- work()],
        case Mode of
            check -> ok;
            measure ->
                [round(Cs,R) || R <- lists:seq(0,2)],
                Samples=lists:append([round(Cs,Id-1+Run+R) || R <- lists:seq(0,29)]),
                io:format("~s~n",[json:encode(#{guest=>Id,run=>Run,samples=>Samples,
                    erts=>list_to_binary(erlang:system_info(version)),
                    otp=>list_to_binary(erlang:system_info(otp_release))})])
        end
    after
        [ok=gen_server:stop(maps:get(tree,C)) || C <- Cs]
    end.
