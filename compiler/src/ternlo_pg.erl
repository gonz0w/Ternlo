%% PostgreSQL v3, local Unix socket only. Each request owns one socket.
%% Closing before COMMIT also rolls an unfinished transaction back.
-module(ternlo_pg).
-export([put_reading/4,get_reading/3,latest/2,check/2]).

put_reading(R,Seq,T,{deadline,D}) when is_integer(Seq),Seq>=0,Seq=<4294967295,
                                      is_integer(T),T>=-32768,T=<32767 ->
    case connection(R,D,fun(S) ->
        command(S,<<"BEGIN ISOLATION LEVEL READ COMMITTED">>,<<"BEGIN">>,D),
        Key=key(R)++[{20,Seq}],
        Status=case query(S,R,insert,Key++[{21,T}],[21],D) of
            [[T]] -> 201;
            [] -> case query(S,R,get,Key,[21],D) of
                [[T]] -> 204;
                [[_]] -> 409;
                [] -> throw('Unavailable')
            end
        end,
        try command(S,<<"COMMIT">>,<<"COMMIT">>,D)
        catch _:_ -> throw('OutcomeUnknown') end,
        Status
    end) of
        {error,'OutcomeUnknown'} ->
            %% Reconcile without replaying a write or assuming a rollback.
            case get_reading(R,Seq,{deadline,D}) of
                {ok,{some,T}} -> {ok,204};
                {ok,{some,_}} -> {ok,409};
                _ -> {error,'OutcomeUnknown'}
            end;
        Answer -> Answer
    end;
put_reading(_,_,_,_) -> {error,'InvalidRequest'}.

get_reading(R,Seq,{deadline,D}) when is_integer(Seq),Seq>=0,Seq=<4294967295 ->
    connection(R,D,fun(S) ->
        case query(S,R,get,key(R)++[{20,Seq}],[21],D) of
            [] -> none;
            [[T]] -> {some,T}
        end
    end);
get_reading(_,_,_) -> {error,'InvalidRequest'}.

latest(R,{deadline,D}) ->
    connection(R,D,fun(S) ->
        case query(S,R,latest,key(R),[20,21],D) of
            [] -> none;
            [[Seq,T]] when Seq>=0,Seq=<4294967295 -> {some,{'Reading',Seq,T}}
        end
    end).

check(R,{deadline,D}) ->
    connection(R,D,fun(S) ->
        [[1]]=query(S,R,check,[],[21],D),unit
    end).

key({repo,_,_,Tenant,Sensor}) -> [{20,Tenant},{20,Sensor}].

connection({repo,Path,_,_,_},D,Fun) ->
    try
        {ok,S}=gen_tcp:connect({local,Path},0,[binary,{active,false},{packet,raw},
                    {send_timeout,500},{send_timeout_close,true}],remaining(D)),
        try
            Start = <<196608:32,"user",0,"ternlo_app",0,"database",0,"postgres",0,
                      "application_name",0,"ternlo",0,"options",0,
                      "-c statement_timeout=1200 -c lock_timeout=800 -c idle_in_transaction_session_timeout=2000",0,0>>,
            ok=gen_tcp:send(S,frame(Start)),
            {$R,<<0:32>>}=recv(S,D),
            []=collect(S,D,[],[],64),
            {ok,Fun(S)}
        after gen_tcp:close(S) end
    catch
        throw:Reason -> {error,Reason};
        error:{badmatch,{error,timeout}} -> {error,'TimedOut'};
        _:_ -> {error,'Unavailable'}
    end.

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

%% Only reviewed query names are available. Parameter and result formats
%% are binary, including signed 16-bit temperatures and 64-bit keys.
query(S,{repo,_,Queries,_,_},Name,Params,Types,D) ->
    remaining(D),
    SQL=maps:get(Name,Queries),
    N=length(Params),
    Parse=[0,SQL,0,<<N:16>>,[<<Oid:32>> || {Oid,_} <- Params]],
    Bind=[0,0,<<1:16,1:16,N:16>>,[parameter(P) || P <- Params],<<1:16,1:16>>],
    ok=gen_tcp:send(S,[msg($P,Parse),msg($B,Bind),msg($D,<<$P,0>>),
                       msg($E,<<0,2:32>>),msg($S,<<>>)]),
    {$1,<<>>}=recv(S,D), {$2,<<>>}=recv(S,D),
    {$T,<<Count:16,Columns/binary>>}=recv(S,D),
    Count=length(Types),
    columns(Columns,Types),
    collect(S,D,Types,[],12).

parameter({20,X}) when X>=0,X=<9223372036854775807 -> <<8:32,X:64/signed>>;
parameter({21,X}) when X>=-32768,X=<32767 -> <<2:32,X:16/signed>>.

columns(<<>>,[]) -> ok;
columns(B,[Oid|Rest]) ->
    [_,<<_:32,_:16,Oid:32,_:16,_:32,1:16,Tail/binary>>]=binary:split(B,<<0>>),
    columns(Tail,Rest).

collect(S,D,Types,Rows,N) when N>0 ->
    case recv(S,D) of
        {$Z,_} -> Rows;
        {$D,<<Count:16,B/binary>>} when Rows=:=[], Count=:=length(Types) ->
            collect(S,D,Types,[row(Types,B)],N-1);
        {Tag,_} when Tag=:=$S;Tag=:=$K;Tag=:=$C;Tag=:=$N ->
            collect(S,D,Types,Rows,N-1);
        _ -> throw('Unavailable')
    end.

row([],<<>>) -> [];
row([20|T],<<8:32,V:64/signed,B/binary>>) -> [V|row(T,B)];
row([21|T],<<2:32,V:16/signed,B/binary>>) -> [V|row(T,B)].
