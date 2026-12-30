-module(score_driver).
-export([run/3]).

workloads() ->
    [{decision,4096,8},{cold,128,1},{snapshot,16384,1},
     {shared_decision,4096,8},{shared_cold,128,1},{shared_snapshot,16384,1},
     {holdout,256,1},{counter,256,1}].

cases() ->
    [T,X,E]=Original=recovery_bench:languages(),
    Shared=[T,{elixir,fun 'Elixir.Boundary':plan/5,fun 'Elixir.Boundary':recover/3},
              {erlang,fun boundary:plan/5,fun boundary:recover/3}],
    Counters=[fun 'bench.sum':counter_recover/3,fun 'Elixir.Boundary':counter/3,
              fun boundary:counter/3],
    [extend(A,B,Replay,Count) ||
        {A,B,{{_,_,Replay},Count}} <- lists:zip3(recovery_bench:cases(Original),
          recovery_bench:cases(Shared),lists:zip([T,X,E],Counters))].

extend(A,B,Replay,Count) ->
    Cycle=[{'Reserve',3},{'Refund',3},{'Debit',2},{'Credit',2}],
    Rows=lists:zip(lists:seq(1,257),lists:append(lists:duplicate(64,Cycle))++[{'Credit',5}]),
    Values=lists:zip(lists:seq(1,257),lists:seq(-127,129)),
    none=Count(none,tl(Values),257),
    {some,3}=Count({some,{3,1}},[{4,2}],4),
    A#{shared_decision=>maps:get(decision,B),shared_cold=>maps:get(cold,B),
       shared_snapshot=>maps:get(snapshot,B),
       holdout=>fun()->{some,{105,0}}=Replay(none,Rows,257) end,
       counter=>fun()->{some,257}=Count(none,Values,257) end}.

rounds(Cs,Offset) ->
    {Left,Right}=lists:split(Offset rem 3,Cs),
    [recovery_bench:sample(C,K,N,W) || {K,N,W} <- workloads(), C <- Right++Left].

run(Id,Run,Mode) ->
    1=erlang:system_info(schedulers_online),
    Cs=cases(),
    [ok=recovery_bench:repeat(1,maps:get(K,C)) || C<-Cs,{K,_,_}<-workloads()],
    case Mode of
        check -> ok;
        profile ->
            io:format("~s~n",[json:encode([profile(C,K,N,W) ||
                         {K,N,W}<-workloads(),C<-Cs])]);
        measure ->
            [rounds(Cs,R) || R<-lists:seq(0,2)],
            Samples=lists:append([rounds(Cs,Id-1+Run+R) || R<-lists:seq(0,29)]),
            io:format("~s~n",[json:encode(#{guest=>Id,run=>Run,samples=>Samples,
                      erts=>list_to_binary(erlang:system_info(version)),
                      otp=>list_to_binary(erlang:system_info(otp_release))})])
    end.

%% Diagnostics only. Trace a single outer call to include its untraced callees.
batch(F,N) -> recovery_bench:repeat(N,F).

profile(C,K,N,W) ->
    F=maps:get(K,C),
    true=erlang:garbage_collect(),
    {reductions,R}=process_info(self(),reductions),
    {G,_,_}=erlang:statistics(garbage_collection),
    ok=batch(F,N),
    {reductions,R1}=process_info(self(),reductions),
    {G1,_,_}=erlang:statistics(garbage_collection),
    MFA={?MODULE,batch,2},
    1=erlang:trace_pattern(MFA,true,[call_memory]),
    1=erlang:trace(self(),true,[call]),
    ok=batch(F,N),
    {call_memory,[{_,1,Words}]}=erlang:trace_info(MFA,call_memory),
    1=erlang:trace(self(),false,[call]),
    1=erlang:trace_pattern(MFA,false,[call_memory]),
    #{language=>maps:get(language,C),workload=>K,operations=>N*W,
      reductions=>R1-R,vm_collections=>G1-G,allocated_words=>Words}.
