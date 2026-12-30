%% Uses the same transaction and actor calls as the long-running service.
-module(warehouse_probe).
-export([run/4]).
-define(W,warehouse_store).

run(Id,Stage,Schema,Socket) ->
    logger:set_primary_config(level,emergency),
    Host=ternlo_rt:open([supervisor,output]),
    {ok,{'Grants',Sup,_,_,_}}=ternlo_rt:grants(Host),
    ok=ternlo_rt:revoke(Host,output),
    {ok,Tree}='warehouse.ledger':boot(Sup),
    Store=?W:open(Id,Schema,Socket),
    ok=stage(Stage,Store,Tree),
    ok=ternlo_rt:stop(Host).

submit(C,K,A,B,U) -> {ok,[<<"debit">>]}=?W:submit(C,K,A,B,U).

%% Only an empty queue (prior owner still live) may wait. Never retry a
%% failed transaction or reissue a command with an ambiguous outcome.
consume(C,T,Phase) -> consume(C,T,Phase,erlang:monotonic_time(millisecond)+8000).
consume(C,T,Phase,End) ->
    case ?W:once(C,T) of
        {ok,[]} ->
            true=erlang:monotonic_time(millisecond)<End,
            timer:sleep(50),
            consume(C,T,Phase,End);
        {ok,Phase} -> ok
    end.

stage(corrupt,C,T) ->
    submit(C,9,3,0,1),
    {error,'Unavailable'}=?W:once(C,T),
    {ok,[{<<"debit">>,-1,0}]}=?W:status(C,9),
    ok;
stage(reserve,C,T) ->
    lists:foreach(fun(K) ->
        submit(C,K,1,0,2),
        ok=consume(C,T,<<"done">>)
    end,lists:seq(1,4)),
    {ok,{4,92,0}}=?W:recover(C,1),
    submit(C,5,1,0,2),
    ok=file:write_file("fault.key",<<"5">>),
    consume(C,T,<<"done">>),
    error(expected_exit);
stage(takeover,C,T) ->
    {ok,{4,92,0}}=?W:recover(C,1),
    ok=consume(C,T,<<"done">>),
    {ok,[{<<"done">>,90,2}]}=?W:status(C,5),
    {ok,[<<"done">>]}=?W:submit(C,5,1,0,2),
    {ok,[<<"conflict">>]}=?W:submit(C,5,1,0,3),
    {ok,{5,90,0}}=?W:recover(C,1),
    ok;
stage(transfer,C,T) ->
    submit(C,6,1,3,7),
    ok=consume(C,T,<<"credit">>),
    {ok,{6,83,7}}=?W:recover(C,1),
    ok=file:write_file("fault.key",<<"6">>),
    consume(C,T,<<"done">>),
    error(expected_exit);
stage(complete,C,T) ->
    {ok,{6,83,7}}=?W:recover(C,1),
    {ok,{0,100,0}}=?W:recover(C,3),
    ok=consume(C,T,<<"done">>),
    {ok,[{<<"done">>,107,3}]}=?W:status(C,6),
    {ok,[<<"done">>]}=?W:submit(C,6,1,3,7),
    {ok,{7,83,0}}=?W:recover(C,1),
    {ok,{1,107,0}}=?W:recover(C,3),
    ok;
stage(refund,C,T) ->
    submit(C,7,1,3,20),
    ok=consume(C,T,<<"credit">>),
    ok=consume(C,T,<<"refund">>),
    ok=consume(C,T,<<"compensated">>),
    {ok,[<<"compensated">>]}=?W:submit(C,7,1,3,20),
    submit(C,8,2,0,101),
    ok=consume(C,T,<<"rejected">>),
    {ok,[]}=?W:once(C,T),
    [{ok,{9,83,0}},{ok,{0,100,0}},{ok,{1,107,0}}]=[?W:recover(C,I)||I<-[1,2,3]],
    ok.
