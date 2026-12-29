%% A single test writer per stage. Only the synced journal crosses VM boundaries.
-module(saga_probe).
-export([run/1]).
-define(M, 'warehouse.transfer').

step(1) -> 'Debit';
step(2) -> 'Credit';
step(3) -> 'Refund'.

row([Seq,K,S,D,U,Action]) -> {Seq,{'Request',K,S,D,U},step(Action)}.

read() ->
    {ok,Bytes} = file:read_file("journal.json"),
    [Head,Rows] = json:decode(Bytes),
    {some,Book} = ?M:recover(lists:map(fun row/1,Rows),Head),
    {Head,Rows,Book}.

balances(Book) ->
    Stock = lists:map(fun(I) -> {some,Pair} = ?M:balance(Book,I), Pair end,[1,2,3]),
    300 = lists:sum([A+H || {A,H} <- Stock]),
    true = lists:all(fun({A,H}) -> A>=0 andalso H>=0 andalso A+H=<120 end,Stock),
    Stock.

%% Stop at a barrier on either side of rename. The caller never receives an ack.
interrupt(Request, Action, Barrier) ->
    Parent = self(),
    {Pid,Ref} = spawn_monitor(fun() ->
        {N,Rows,Book} = read(),
        {'Request',K,S,D,U} = Request,
        Step = step(Action),
        {some,Step} = ?M:retry(Book,Request),
        {'Applied',Next} = ?M:deliver(Book,Request,Step),
        balances(Next),
        Pending = [N+1,Rows++[[N+1,K,S,D,U,Action]]],
        ok = file:write_file("pending",json:encode(Pending),[sync]),
        case Barrier of
            before_commit -> ok;
            after_commit -> ok = file:rename("pending","journal.json")
        end,
        Parent ! {self(),Barrier},
        receive acknowledge -> error(unexpected_ack) end
    end),
    receive
        {Pid,Barrier} -> exit(Pid,kill);
        {'DOWN',Ref,process,Pid,_} -> error(worker_failed)
    after 3000 -> error(barrier_timeout)
    end,
    receive {'DOWN',Ref,process,Pid,killed} -> ok after 3000 -> error(worker_timeout) end.

run(Stage) ->
    A = {'Request',1,1,2,7},
    B = {'Request',2,1,3,21},
    C = {'Request',3,1,2,73},
    stage(Stage,A,B,C),
    {ok,Journal} = file:read_file("journal.json"),
    io:format("~s~n",[Journal]).

stage(1,A,B,C) ->
    {0,[],Empty} = read(),
    'OutOfOrder' = ?M:deliver(Empty,A,'Credit'),
    interrupt(A,1,after_commit),
    interrupt(B,1,after_commit),
    interrupt(C,1,after_commit),
    {3,_,Held} = read(),
    {some,'Rejected'} = ?M:status(Held,3),
    [{72,28},{100,0},{100,0}] = balances(Held);
stage(2,A,B,C) ->
    {3,Rows,Held} = read(),
    {'Duplicate','Crediting'} = ?M:deliver(Held,A,'Debit'),
    {'Duplicate','Rejected'} = ?M:deliver(Held,C,'Debit'),
    'OutOfOrder' = ?M:deliver(Held,B,'Refund'),
    'Conflict' = ?M:deliver(Held,{'Request',1,1,2,8},'Credit'),
    interrupt(A,2,before_commit),
    {3,Rows,Held} = read(),
    interrupt(A,2,after_commit),
    interrupt(B,2,after_commit),
    {5,_,Pending} = read(),
    [{72,21},{107,0},{100,0}] = balances(Pending);
stage(3,A,B,C) ->
    {5,_,Pending} = read(),
    {'Duplicate','Done'} = ?M:deliver(Pending,A,'Credit'),
    {'Duplicate','Refunding'} = ?M:deliver(Pending,B,'Credit'),
    interrupt(B,3,after_commit),
    {6,_,Final} = read(),
    {'Duplicate','Compensated'} = ?M:deliver(Final,B,'Refund'),
    none = ?M:retry(Final,A),
    none = ?M:retry(Final,B),
    none = ?M:retry(Final,C),
    [{93,0},{107,0},{100,0}] = balances(Final).
