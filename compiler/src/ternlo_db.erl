%% Bounded pool. The borrower owns the socket during each lease so process
%% termination discards the connection, including any unfinished transaction.
-module(ternlo_db).
-behaviour(gen_server).
-export([start_link/2,init/1,handle_call/3,handle_info/2,handle_cast/2,
         grant/5,query/4,transaction/3,ready/2]).
start_link(Path,Size) -> gen_server:start_link(?MODULE,{Path,Size},[]).
init({Path,Size}) -> {ok,{Path,Size,[],#{}}}.
handle_call(stats,_,{_,Size,_,Busy}=State) -> {reply,{map_size(Busy),Size},State};
handle_call(checkout,{Pid,_},{Path,Size,Idle,Busy}=State) ->
    case map_size(Busy)<Size of
        false -> {reply,full,State};
        true ->
            Ref=monitor(process,Pid),
            {Socket,Rest}=lend(Idle,Pid),
            {reply,{Ref,Socket,Path},{Path,Size,Rest,Busy#{Ref=>Pid}}}
    end;
handle_call({release,Ref,S},{Pid,_},{Path,Size,Idle,Busy}) ->
    Pid=maps:get(Ref,Busy),
    demonitor(Ref,[flush]),
    Next=case S of none -> Idle; _ -> [S|Idle] end,
    {reply,ok,{Path,Size,Next,maps:remove(Ref,Busy)}}.
handle_info({'DOWN',Ref,process,_,_},{P,N,I,B}) -> {noreply,{P,N,I,maps:remove(Ref,B)}};
handle_info(_,S)->{noreply,S}.
handle_cast(_,S)->{noreply,S}.
lend([],_) -> {none,[]};
lend([S|Tail],Pid) ->
    case gen_tcp:controlling_process(S,Pid) of
        ok -> {S,Tail};
        _ -> gen_tcp:close(S),lend(Tail,Pid)
    end.

grant(Pool,Plan,Scope,Write,D) -> {db,Pool,Plan,Scope,Write,D}.
ready({db,Pool,Plan,_,_,_},D) ->
    lease(Pool,D,fun(S)->
        [true]=execute(S,maps:get(<<"check">>,Plan),[],[],[<<"boolean">>],D),
        true
    end)=:=true.

lease(Pool,D,Fun) ->
    try
        remaining(D),
        case gen_server:call(Pool,checkout,infinity) of
            full -> {error,'Overloaded'};
            {Ref,Existing,Path} ->
                try
                    Socket=case Existing of none -> connect(Path,D); _ -> Existing end,
                    try
                        Value=Fun(Socket),
                        ok=gen_tcp:controlling_process(Socket,Pool),
                        ok=gen_server:call(Pool,{release,Ref,Socket},infinity),
                        Value
                    catch C:E:Stack ->
                        gen_tcp:close(Socket),erlang:raise(C,E,Stack)
                    end
                catch Class:Reason:Trace ->
                    gen_server:call(Pool,{release,Ref,none},infinity),
                    erlang:raise(Class,Reason,Trace)
                end
        end
    catch
        throw:'TimedOut' -> {error,'TimedOut'};
        throw:'OutcomeUnknown' -> {error,'OutcomeUnknown'};
        throw:'InvalidRequest' -> {error,'InvalidRequest'};
        error:{badmatch,{error,timeout}} -> {error,'TimedOut'};
        _:_ -> {error,'Unavailable'}
    end.

transaction({db,Pool,Plan,Scope,Write,Limit},Fun,{deadline,Requested}) ->
    D=min(Requested,Limit),
    lease(Pool,D,fun(S) ->
        command(S,<<"BEGIN ISOLATION LEVEL READ COMMITTED">>,<<"BEGIN">>,D),
        Key=make_ref(),
        put(Key,S),
        Result=try Fun({tx,Key,Plan,Scope,Write,D}) after erase(Key) end,
        case Result of
            {ok,_} ->
                remaining(D),
                try command(S,<<"COMMIT">>,<<"COMMIT">>,D)
                catch _:_ -> throw('OutcomeUnknown') end;
            {error,_} -> command(S,<<"ROLLBACK">>,<<"ROLLBACK">>,D)
        end,
        Result
    end);
transaction(_,_,_)->{error,'Denied'}.

query({Kind,Handle,Plan,Scope,Write,Limit},Name,Args,{deadline,Requested}) ->
    D=min(Limit,Requested),
    #{<<"sql">>:=Sql,<<"params">>:=Params,<<"results">>:=Types,<<"op">>:=Op}=
        maps:get(Name,maps:get(<<"queries">>,Plan)),
    Run=fun(S)->{ok,execute(S,Sql,Scope++Args,Params,Types,D)} end,
    Start=erlang:monotonic_time(microsecond),
    Result=try case {Kind,Op,Write} of
        {db,<<"read">>,_} -> lease(Handle,D,Run);
        {tx,_,_} when Write orelse Op=:= <<"read">> ->
            case get(Handle) of undefined -> {error,'Denied'}; S -> Run(S) end;
        _ -> {error,'Denied'}
    end catch C:E:Stack ->
        ternlo_web:span(Name,Start,error),erlang:raise(C,E,Stack)
    end,
    ternlo_web:span(Name,Start,element(1,Result)),
    Result.

connect(Path,D) ->
    {ok,S}=gen_tcp:connect({local,Path},0,[binary,{active,false},{packet,raw},
        {send_timeout,500},{send_timeout_close,true}],remaining(D)),
    try
        Start = <<196608:32,"user",0,"ternlo_app",0,"database",0,"postgres",0,
                  "application_name",0,"ternlo_web",0,"options",0,
                  "-c statement_timeout=1500 -c lock_timeout=900 -c idle_in_transaction_session_timeout=2200",0,0>>,
        ok=gen_tcp:send(S,frame(Start)),
        {$R,<<0:32>>}=recv(S,D),
        []=collect(S,D,[],[],64,65536),S
    catch C:E:Stack -> gen_tcp:close(S),erlang:raise(C,E,Stack) end.

remaining(D) ->
    case D-erlang:monotonic_time(millisecond) of
        T when T>0 -> min(2000,T);
        _ -> throw('TimedOut')
    end.

frame(B) -> [<<(iolist_size(B)+4):32>>,B].
msg(Tag,B) -> [Tag,frame(B)].
recv(S,D) ->
    {ok,<<Tag,Size:32>>}=gen_tcp:recv(S,5,remaining(D)),
    true=Size>=4 andalso Size=<8192,
    case Size of
        4 -> {Tag,<<>>};
        _ -> {ok,B}=gen_tcp:recv(S,Size-4,remaining(D)),{Tag,B}
    end.

command(S,SQL,Expected,D) ->
    remaining(D),
    ok=gen_tcp:send(S,msg($Q,[SQL,0])),
    {$C,Tag}=recv(S,D),
    true=Tag=:= <<Expected/binary,0>>,
    {$Z,_}=recv(S,D),ok.

execute(S,SQL,Values,Params,Types,D) ->
    remaining(D),
    N=length(Params),
    Parse=[0,SQL,0,<<N:16>>,[<<(oid(T)):32>> || T<-Params]],
    Bind=[0,0,<<1:16,1:16,N:16>>,[param(T,V)||{T,V}<-lists:zip(Params,Values)],<<1:16,1:16>>],
    ok=gen_tcp:send(S,[msg($P,Parse),msg($B,Bind),msg($D,<<$P,0>>),
                      msg($E,<<0,101:32>>),msg($S,<<>>)]),
    {$1,<<>>}=recv(S,D), {$2,<<>>}=recv(S,D),
    {$T,<<Count:16,Columns/binary>>}=recv(S,D),
    Count=length(Types),
    columns(Columns,Types),
    collect(S,D,Types,[],105,65536).

oid(T) ->
    case string:trim(T,trailing,"?") of
        <<"bigint">> -> 20;
        <<"integer">> -> 23;
        <<"smallint">> -> 21;
        <<"boolean">> -> 16;
        <<"text">> -> 25
    end.
param(T,V) ->
    case {binary:last(T),V} of
        {$?,none} -> <<-1:32>>;
        {$?,{some,X}} -> encode(oid(T),X);
        _ -> encode(oid(T),V)
    end.
encode(20,N) -> int(N,64);
encode(23,N) -> int(N,32);
encode(21,N) -> int(N,16);
encode(16,true) -> <<1:32,1>>;
encode(16,false) -> <<1:32,0>>;
encode(25,B) when is_binary(B),byte_size(B)=<4096 -> <<(byte_size(B)):32,B/binary>>;
encode(_,_) -> throw('InvalidRequest').
int(N,Bits) when is_integer(N),N>=-(1 bsl (Bits-1)),N<(1 bsl (Bits-1)) ->
    <<(Bits div 8):32,N:Bits/signed>>;
int(_,_) -> throw('InvalidRequest').

columns(<<>>,[]) -> ok;
columns(B,[T|Rest]) ->
    Oid=oid(T),
    [_,<<_:32,_:16,Oid:32,_:16,_:32,1:16,Tail/binary>>]=binary:split(B,<<0>>),
    columns(Tail,Rest).

collect(S,D,Types,Rows,N,Budget) when N>0,Budget>=0 ->
    case recv(S,D) of
        {$Z,<<Status>>} when Status=:= $I;Status=:= $T -> lists:reverse(Rows);
        {$D,<<Count:16,B/binary>>} when Count=:=length(Types),length(Rows)<100 ->
            Value=case row(Types,B) of [X]->X; Xs->list_to_tuple(Xs) end,
            collect(S,D,Types,[Value|Rows],N-1,Budget-byte_size(B));
        {Tag,_} when Tag=:=$S;Tag=:=$K;Tag=:=$C;Tag=:=$N ->
            collect(S,D,Types,Rows,N-1,Budget);
        _ -> throw('Unavailable')
    end.
row([],<<>>) -> [];
row([T|Ts],<<-1:32/signed,Rest/binary>>) ->
    $?=binary:last(T),[none|row(Ts,Rest)];
row([T|Ts],<<N:32,B:N/binary,Rest/binary>>) ->
    V=decode(oid(T),B),
    [case binary:last(T) of $?->{some,V}; _->V end|row(Ts,Rest)].
decode(20,<<V:64/signed>>)->V;
decode(23,<<V:32/signed>>)->V;
decode(21,<<V:16/signed>>)->V;
decode(16,<<0>>)->false;
decode(16,<<1>>)->true;
decode(25,B)->B=unicode:characters_to_binary(B).
