%% Fixed peer, version and scope. No redirect following or implicit retries.
-module(ternlo_remote).
-export([client/3,put_reading/4,get_reading/3]).

client(State,Port,Token) ->
    {remote,Port,filename:join(State,"ca.pem"),Token}.

put_reading(C,N,T,D) when is_integer(T),T>=-32768,T=<32767 ->
    request(C,put,N,<<1,N:32,T:16/signed>>,D);
put_reading(_,_,_,_) -> {error,'InvalidRequest'}.
get_reading(C,N,D) -> request(C,get,N,<<>>,D).

request({remote,Port,CA,Token},Method,N,Body,{deadline,D}) when is_integer(N),N>=0,N=<4294967295 ->
    Opts=[binary,{active,false},{verify,verify_peer},{cacertfile,CA},
          {server_name_indication,"localhost"},{versions,['tlsv1.3']},
          {log_level,none},{send_timeout,500}],
    try ssl:connect({127,0,0,1},Port,Opts,ternlo_http:remaining(D)) of
        {ok,S} ->
            try
                Remaining=min(3000,ternlo_http:remaining(D)),
                Verb=case Method of put -> "PUT"; get -> "GET" end,
                Req=[Verb," /sensors/7/readings/",integer_to_list(N)," HTTP/1.1\r\n",
                     "Host: localhost\r\nConnection: close\r\nX-Ternlo-Version: 1\r\n",
                     "X-Timeout-Ms: ",integer_to_list(Remaining),"\r\n",
                     "Authorization: Bearer ",Token,"\r\nContent-Type: application/octet-stream\r\n",
                     "Content-Length: ",integer_to_list(byte_size(Body)),"\r\n\r\n",Body],
                ok=ssl:send(S,Req),
                {<<"HTTP/1.1 ",Status:3/binary," ",_/binary>>,H,Rest}=ternlo_http:headers(S,D,<<>>),
                <<"1">>=maps:get(<<"x-ternlo-version">>,H),
                B=ternlo_http:body(S,H,Rest,1024,D),
                decode(Method,binary_to_integer(Status),N,B)
            catch
                _:_ when Method=:=put -> {error,'OutcomeUnknown'};
                throw:408 -> {error,'TimedOut'};
                _:_ -> {error,'Unavailable'}
            after ssl:close(S,100) end;
        {error,timeout} -> {error,'TimedOut'};
        _ -> {error,'Unavailable'}
    catch throw:408 -> {error,'TimedOut'}; _:_ -> {error,'Unavailable'} end;
request(_,_,_,_,_) -> {error,'InvalidRequest'}.

decode(get,200,N,B) ->
    #{<<"sensor">>:=7,<<"sequence">>:=N,<<"tenths">>:=T,<<"alert">>:=A}=Row=json:decode(B),
    true=map_size(Row)=:=4 andalso is_boolean(A) andalso is_integer(T) andalso T>=-32768 andalso T=<32767,
    {ok,{some,T}};
decode(get,404,_,_) -> {ok,none};
decode(put,201,_,B) -> #{<<"stored">>:=true}=json:decode(B),{ok,201};
decode(put,204,_,<<>>) -> {ok,204};
decode(put,409,_,_) -> {ok,409};
decode(_,Code,_,_) when Code=:=401; Code=:=403 -> {error,'Denied'};
decode(put,_,_,_) -> {error,'OutcomeUnknown'};
decode(get,504,_,_) -> {error,'TimedOut'};
decode(_,_,_,_) -> {error,'Unavailable'}.
