%% The host selects the TLS peer, trust root and identity. Only GET is retried.
-module(ternlo_client).
-export([request/5]).

request({client,Port,CA,Token},Method,Path,Value,{deadline,D}) ->
    try
        true=lists:member(Method,[<<"GET">>,<<"PUT">>,<<"POST">>,<<"PATCH">>,<<"DELETE">>]),
        true=byte_size(Path)=<2048,
        match=re:run(Path,<<"\\A(/[A-Za-z0-9_-]+)+\\z">>,[{capture,none}]),
        Body=case Method of
            <<"GET">> -> 'JNull'=Value,<<>>;
            _ -> {ok,B}=ternlo_json:encode(Value),B
        end,
        Options=[binary,{active,false},{verify,verify_peer},{cacertfile,CA},
                 {server_name_indication,"localhost"},{versions,['tlsv1.3']},{log_level,none},{send_timeout,500}],
        {Trace,Parent}=ternlo_web:trace(),
        Call=fun()->attempt(Port,Options,Token,Method,Path,Body,D,Trace,Parent) end,
        case Call() of
            {ok,{503,_}}=R when Method=:= <<"GET">> -> retry(Call,D,1000,R);
            {error,'Unavailable'}=R when Method=:= <<"GET">> -> retry(Call,D,50,R);
            R -> R
        end
    catch throw:408 -> {error,'TimedOut'}; _:_ -> {error,'InvalidRequest'} end.

retry(Call,D,Delay,R) ->
    case D-erlang:monotonic_time(millisecond)>Delay+100 of
        true -> timer:sleep(Delay),Call();
        false -> R
    end.

attempt(Port,Options,Token,M,P,B,D,Trace,Parent) ->
    case ssl:connect({127,0,0,1},Port,Options,ternlo_http:remaining(D)) of
        {ok,S} ->
            try
                Budget=integer_to_binary(min(5000,ternlo_http:remaining(D))),
                ok=ssl:send(S,[M," ",P," HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n",
                       "Traceparent: 00-",Trace,"-",Parent,"-01\r\nX-Timeout-Ms: ",Budget,
                       "\r\nAuthorization: Bearer ",Token,"\r\nContent-Type: application/json\r\n",
                       "Content-Length: ",integer_to_binary(byte_size(B)),"\r\n\r\n",B]),
                {<<"HTTP/1.1 ",Digits:3/binary," ",_/binary>>,H,Rest}=ternlo_http:headers(S,D,<<>>),
                Trace=maps:get(<<"x-trace-id">>,H,Trace),
                Code=binary_to_integer(Digits),
                true=Code>=200 andalso Code=<599,
                Data=ternlo_http:body(S,H,Rest,65536,D),
                case {Code,Data} of
                    {204,<<>>} -> {ok,{204,'JNull'}};
                    {504,_} when M=/= <<"GET">> -> {error,'OutcomeUnknown'};
                    _ ->
                        <<"application/json">>=maps:get(<<"content-type">>,H),
                        {ok,Json}=ternlo_json:decode(Data),
                        {ok,{Code,Json}}
                end
            catch
                _:_ when M=/= <<"GET">> -> {error,'OutcomeUnknown'};
                throw:408 -> {error,'TimedOut'};
                _:_ -> {error,'Unavailable'}
            after ssl:close(S,100) end;
        {error,timeout} -> {error,'TimedOut'};
        _ -> {error,'Unavailable'}
    end.
