%% Single HTTP/1.1 exchange per TLS connection. Fixed, non-overlapping routes.
-module(ternlo_http).
-export([start_link/2,accept/2,headers/3,body/5,remaining/1,trace/0]).

start_link(L,C) -> {ok,spawn_link(?MODULE,accept,[L,C])}.
accept(L,C) ->
    case ssl:transport_accept(L) of
        {ok,Socket} ->
            try ssl:handshake(Socket,2000) of
                {ok,S} -> serve(S,C);
                _ -> ok
            catch _:_ -> ok
            after ssl:close(Socket,200) end,
            accept(L,C);
        {error,closed} -> ok;
        _ -> exit(listener_failed)
    end.

trace() -> binary:encode_hex(crypto:strong_rand_bytes(16),lowercase).
remaining(Until) ->
    case Until-erlang:monotonic_time(millisecond) of
        T when T>0 -> T;
        _ -> throw(408)
    end.

headers(S,D,Acc) ->
    case binary:split(Acc,<<"\r\n\r\n">>) of
        [Head,Rest] when byte_size(Head)=<8192 ->
            [Line|Fields]=binary:split(Head,<<"\r\n">>,[global]),
            require(length(Fields)=<32,431),
            H=lists:foldl(fun header/2,#{},Fields),
            require(not maps:is_key(<<"transfer-encoding">>,H),400),
            {Line,H,Rest};
        [_] when byte_size(Acc)=<8192 ->
            case ssl:recv(S,0,remaining(D)) of
                {ok,B} -> headers(S,D,<<Acc/binary,B/binary>>);
                _ -> throw(408)
            end;
        _ -> throw(431)
    end.

header(Line,Map) ->
    case binary:split(Line,<<":">>) of
        [Name,Value] ->
            require(re:run(Name,<<"\\A[A-Za-z0-9-]+\\z">>,[{capture,none}])=:=match,400),
            K=string:lowercase(Name),
            require(not maps:is_key(K,Map),400),
            require(re:run(Value,<<"[[:cntrl:]]">>,[{capture,none}])=:=nomatch,400),
            Map#{K=>string:trim(Value)};
        _ -> throw(400)
    end.

body(S,H,Rest,Max,D) ->
    Len=maps:get(<<"content-length">>,H,<<"0">>),
    require(re:run(Len,<<"\\A[0-9]{1,10}\\z">>,[{capture,none}])=:=match,400),
    N=binary_to_integer(Len),
    require(N=<Max,413),
    require(byte_size(Rest)=<N,400),
    case N-byte_size(Rest) of
        0 -> Rest;
        Missing ->
            case ssl:recv(S,Missing,remaining(D)) of
                {ok,B} -> <<Rest/binary,B/binary>>;
                _ -> throw(408)
            end
    end.

require(true,_) -> ok;
require(false,Status) -> throw(Status).

serve(S,C) ->
    Start=erlang:monotonic_time(millisecond),
    Trace=trace(),
    {Status,Body,Extra}=try
        {Line,H,Rest}=headers(S,Start+3000,<<>>),
        require(maps:is_key(<<"host">>,H),400),
        require(maps:get(<<"x-ternlo-version">>,H,<<"1">>)=:= <<"1">>,400),
        D={deadline,Start+budget(H)},
        case binary:split(Line,<<" ">>,[global]) of
            [<<"GET">>,<<"/ready">>,<<"HTTP/1.1">>] ->
                <<>>=body(S,H,Rest,0,element(2,D)),
                require(ternlo_service:ready(C,D),503),
                {200,#{ready=>true},[]};
            [Method,Path,<<"HTTP/1.1">>] ->
                authorize(H,C),
                route(Method,Path,S,H,Rest,C,D,Trace);
            _ -> throw(400)
        end
    catch
        throw:Code when is_integer(Code) -> failure(Code);
        _:_ -> failure(500)
    end,
    Payload=case Status of 204 -> <<>>; _ -> iolist_to_binary(json:encode(Body)) end,
    Entity=case Status of
        204 -> [];
        _ -> ["Content-Type: application/json\r\nContent-Length: ",integer_to_list(byte_size(Payload)),"\r\n"]
    end,
    Sent=ssl:send(S,["HTTP/1.1 ",integer_to_list(Status)," ",reason(Status),"\r\n",
        "Connection: close\r\nCache-Control: no-store\r\nX-Ternlo-Version: 1\r\nX-Trace-Id: ",
        Trace,"\r\n",Extra,Entity,"\r\n",Payload]),
    ternlo_service:log(#{event=>http,trace_id=>Trace,status=>Status,delivered=>Sent=:=ok,
                        duration_ms=>erlang:monotonic_time(millisecond)-Start}).

budget(H) ->
    B=maps:get(<<"x-timeout-ms">>,H,<<"3000">>),
    require(re:run(B,<<"\\A[1-9][0-9]{0,5}\\z">>,[{capture,none}])=:=match,400),
    min(3000,binary_to_integer(B)).

authorize(H,#{token:=Token}) ->
    case maps:get(<<"authorization">>,H,<<>>) of
        <<"Bearer ",B/binary>> when byte_size(B)=:=byte_size(Token) ->
            require(crypto:hash_equals(Token,B),401);
        _ -> throw(401)
    end.

route(Method,Path,S,H,Rest,C,D,Trace) ->
    case binary:split(Path,<<"/">>,[global]) of
        [<<>>,<<"sensors">>,Sensor|Parts] ->
            require(Sensor=:= <<"7">>,403),
            operation(Method,Parts,Path,S,H,Rest,C,D,Trace);
        _ -> throw(404)
    end.

operation(<<"GET">>,[<<"latest">>],_,S,H,Rest,C,D,Trace) ->
    <<>>=body(S,H,Rest,0,element(2,D)),
    case span(Trace,latest,fun()->ternlo_service:refresh(C,D) end) of
        {some,{'Reading',Seq,T}} -> reading(Seq,T);
        none -> throw(404)
    end;
operation(Method,[<<"readings">>,Digits],Path,S,H,Rest,#{repo:=Repo}=C,D,Trace) ->
    require(re:run(Digits,<<"\\A(0|[1-9][0-9]{0,9})\\z">>,[{capture,none}])=:=match,400),
    Seq=binary_to_integer(Digits),
    require(Seq=<4294967295,400),
    case Method of
        <<"PUT">> ->
            require(maps:get(<<"content-type">>,H,<<>>)=:= <<"application/octet-stream">>,415),
            Packet=body(S,H,Rest,7,element(2,D)),
            Status=span(Trace,put,fun()->'service.readings':put(Repo,Seq,Packet,D) end),
            case Status of
                201 ->
                    _=ternlo_service:refresh(C,D),
                    {201,#{stored=>true},["Location: ",Path,"\r\n"]};
                204 -> {204,#{},[]};
                _ -> throw(Status)
            end;
        <<"GET">> ->
            <<>>=body(S,H,Rest,0,element(2,D)),
            case span(Trace,get,fun()->'service.readings':get(Repo,Seq,D) end) of
                {some,T} -> reading(Seq,T);
                none -> throw(404)
            end;
        _ -> throw(405)
    end;
operation(_,_,_,_,_,_,_,_,_) -> throw(404).

span(Trace,Name,Fun) ->
    Start=erlang:monotonic_time(microsecond),
    Result=Fun(),
    ternlo_service:log(#{event=>operation,trace_id=>Trace,operation=>Name,
        duration_us=>erlang:monotonic_time(microsecond)-Start,result=>element(1,Result)}),
    case Result of
        {ok,V} -> V;
        {error,'OutcomeUnknown'} -> throw(504);
        {error,'TimedOut'} -> throw(504);
        {error,_} -> throw(503)
    end.

reading(Seq,T) ->
    {200,#{sensor=>7,sequence=>Seq,tenths=>T,alert=>'service.readings':alert(T)},[]}.

failure(401) -> {401,#{error=><<"unauthorized">>},["WWW-Authenticate: Bearer\r\n"]};
failure(504) -> {504,#{error=><<"outcome_unknown">>},[]};
failure(Status) -> {Status,#{error=>reason(Status)},[]}.

reason(201) -> <<"Created">>;
reason(204) -> <<"No Content">>;
reason(200) -> <<"OK">>;
reason(400) -> <<"Bad Request">>;
reason(401) -> <<"Unauthorized">>;
reason(403) -> <<"Forbidden">>;
reason(404) -> <<"Not Found">>;
reason(405) -> <<"Method Not Allowed">>;
reason(408) -> <<"Request Timeout">>;
reason(409) -> <<"Conflict">>;
reason(413) -> <<"Content Too Large">>;
reason(415) -> <<"Unsupported Media Type">>;
reason(431) -> <<"Headers Too Large">>;
reason(503) -> <<"Unavailable">>;
reason(504) -> <<"Gateway Timeout">>;
reason(_) -> <<"Internal Error">>.
