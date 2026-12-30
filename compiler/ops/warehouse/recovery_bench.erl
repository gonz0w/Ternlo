%% Common driver. All rows and expectations are constructed before timing.
-module(recovery_bench).
-export([run/2, languages/0, cases/1, sample/4, repeat/2]).

languages() ->
    [{ternlo,fun 'warehouse.workflow':plan/5,fun 'warehouse.stock':stock_recover/3},
     {elixir,fun 'Elixir.WarehouseElixir':plan/5,fun 'Elixir.WarehouseElixir':recover/3},
     {erlang,fun warehouse_erlang:plan/5,fun warehouse_erlang:recover/3}].

decisions() ->
    [{<<"debit">>,0,10,100,0,{some,{true,90,<<"done">>}}},
     {<<"debit">>,2,10,100,0,{some,{true,90,<<"credit">>}}},
     {<<"debit">>,2,101,100,0,{some,{false,100,<<"rejected">>}}},
     {<<"credit">>,3,10,100,10,{some,{true,110,<<"done">>}}},
     {<<"credit">>,3,11,100,10,{some,{false,100,<<"refund">>}}},
     {<<"refund">>,3,10,90,10,{some,{true,100,<<"compensated">>}}},
     {<<"refund">>,2,11,90,10,none},
     {<<"done">>,2,11,90,10,none}].

cases(Languages) ->
    Cycle=[{'Reserve',2},{'Refund',2},{'Reserve',1},{'Release',1},{'Credit',2},
           {'Debit',1},{'Credit',1},{'Debit',1},{'Credit',1},{'Debit',1},{'Credit',1},{'Debit',1}],
    Rows=lists:zip(lists:seq(1,602),lists:append(lists:duplicate(50,Cycle))++
                  [{'Reserve',7},{'Release',7}]),
    Tail=lists:nthtail(600,Rows),
    Base={some,{600,{100,0}}},
    D=decisions(),
    [begin
        none=Replay(none,Tail,602),
        none=Replay({some,{599,{100,0}}},Tail,602),
        none=Replay(Base,Tail,603),
        {some,{93,7}}=Replay(Base,[hd(Tail)],601),
        #{language=>Name,
          decision=>fun()->lists:foreach(fun({P,B,N,A,H,Expected}) ->
              Expected=Plan(P,B,N,A,H)
          end,D) end,
          cold=>fun()-> {some,{93,0}}=Replay(none,Rows,602) end,
          snapshot=>fun()-> {some,{93,0}}=Replay(Base,Tail,602) end}
    end || {Name,Plan,Replay} <- Languages].

repeat(0,_) -> ok;
repeat(N,F) -> F(),repeat(N-1,F).

sample(Case,Kind,Count,Width) ->
    F=maps:get(Kind,Case),
    true=erlang:garbage_collect(),
    Start=erlang:monotonic_time(nanosecond),
    ok=repeat(Count,F),
    Elapsed=erlang:monotonic_time(nanosecond)-Start,
    [maps:get(language,Case),Kind,Elapsed,Count*Width].

rounds(Cases,Offset) ->
    {A,B}=lists:split(Offset rem 3,Cases),
    [sample(C,K,N,W) || {K,N,W} <- [{decision,4096,8},{cold,128,1},{snapshot,16384,1}],
                          C <- B++A].

run(Id,Mode) ->
    1=erlang:system_info(schedulers_online),
    Cs=cases(languages()),
    case Mode of
        check ->
            [repeat(1,maps:get(K,C)) || C<-Cs,K<-[decision,cold,snapshot]],
            ok;
        measure ->
            [rounds(Cs,R) || R<-lists:seq(0,2)],
            Samples=lists:append([rounds(Cs,Id-1+R) || R<-lists:seq(0,29)]),
            io:format("~s~n",[json:encode(#{otp=>list_to_binary(erlang:system_info(otp_release)),
                                            samples=>Samples})])
    end.
