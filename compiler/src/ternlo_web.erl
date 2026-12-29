%% Route registration is pure. Only the trusted host binds a TLS listener.
-module(ternlo_web).
-behaviour(supervisor).
-include_lib("kernel/include/file.hrl").
-export([h2_read/3,start/0,init/1,start_link/2,accept/2,compile_routes/2,span/3,trace/0]).

start() ->
    logger:set_primary_config(level,emergency),
    try
        {ok,_}=application:ensure_all_started(ssl),
        false=erlang:is_alive(),
        non_existing=code:which(elixir),
        [Mode,State,PortText]=init:get_plain_arguments(),
        Port=list_to_integer(PortText),
        true=Port>=1024 andalso Port=<65535,
        case Mode of
            "serve" -> run(State,Port,State,#{});
            "deploy" ->
                Secrets=filename:join(State,"secrets"),
                private(Secrets,directory),
                [private(filename:join(Secrets,F),regular)||F<-["server.key","identities.json"]],
                Overrides=read(State,"runtime.json"),
                []=maps:keys(maps:without([<<"pool_size">>,<<"workers">>,<<"request_ms">>,<<"max_body">>],Overrides)),
                run(State,Port,Secrets,Overrides);
            "probe" ->
                Client={client,Port,filename:join(State,"ca.pem"),token(State,<<"reader">>)},
                case 'web.app':probe(Client,ternlo_rt:deadline(3000)) of
                    {ok,{Code,Body}} ->
                        {ok,B}=ternlo_json:encode(Body),
                        log(#{event=>probe,status=>Code,body=>json:decode(B)});
                    {error,Reason} -> log(#{event=>probe_failed,reason=>Reason}),halt(1)
                end
        end,
        halt()
    catch _:_:Stack ->
        log(#{event=>boot_failed,frames=>[atom_to_binary(F)||{_,F,_,_}<-Stack]}),halt(1)
    end.

read(Dir,File) ->
    {ok,B}=file:read_file(filename:join(Dir,File)),json:decode(B).
token(State,Name) ->
    match=re:run(Name,<<"\\A[a-z][a-z0-9_]{0,30}\\z">>,[{capture,none}]),
    {ok,B}=file:read_file(filename:join(State,binary_to_list(Name)++".token")),
    T=string:trim(B),
    match=re:run(T,<<"\\A[0-9a-f]{64}\\z">>,[{capture,none}]),T.

private(Path,Type) ->
    {ok,#file_info{type=Type,mode=Mode}}=file:read_link_info(Path),
    0=Mode band 8#077.

identity(Secrets,#{<<"name">>:=Name}=I,Strict) ->
    match=re:run(Name,<<"\\A[a-z][a-z0-9_]{0,30}\\z">>,[{capture,none}]),
    case Strict of
        true ->
            private(filename:join(Secrets,binary_to_list(Name)++".token"),regular),
            4=map_size(I);
        false -> ok
    end,
    {crypto:hash(sha256,token(Secrets,Name)),I}.

run(State,Port,Secrets,Overrides) ->
    process_flag(trap_exit,true),
    Root=filename:dirname(filename:dirname(code:which(?MODULE))),
    Plan=read(Root,"sql/plan.json"),
    #{<<"workers">>:=N,<<"pool_size">>:=Size,<<"max_body">>:=Max,
      <<"scope_parameter">>:=Scope,<<"request_ms">>:=Budget}=maps:merge(read(Root,"web.json"),Overrides),
    {ok,Lock}=case file:read_file(filename:join([Root,"ebin","packages.lock"])) of
        {error,enoent} when State=:=Secrets -> {ok,<<>>}; Pair -> Pair end,
    persistent_term:put({?MODULE,build},binary:encode_hex(crypto:hash(sha256,Lock),lowercase)),
    true=is_integer(N) andalso N>=1 andalso N=<128 andalso is_integer(Size)
        andalso Size>=1 andalso Size=<N andalso is_integer(Max) andalso Max>=1
        andalso Max=<65536 andalso is_integer(Budget) andalso Budget>0 andalso Budget=<5000,
    Routes=compile_routes('web.app':routes(),Scope),
    Ids=[identity(Secrets,I,Secrets=/=State)||I<-read(Secrets,"identities.json")],
    true=length(Ids)>0 andalso length(Ids)=:=length(lists:ukeysort(1,Ids)),
    lists:foreach(fun({_,I}) ->
        #{<<"tenant">>:=Tenant,<<"resources">>:=Resources,<<"permissions">>:=Permissions}=I,
        true=is_integer(Tenant) andalso Tenant>0 andalso Tenant=<9223372036854775807,
        true=lists:all(fun(R)->is_integer(R) andalso R>=0 andalso R=<4294967295 end,Resources),
        true=lists:all(fun(P)->lists:member(P,[<<"read">>,<<"write">>,<<"metrics">>]) end,Permissions)
    end,Ids),
    {ok,Pool}=ternlo_db:start_link(filename:join(State,".s.PGSQL.55439"),Size),
    Drain=filename:join(State,"drain."++os:getpid()),
    ets:new(ternlo_metrics,[named_table,public,set,{write_concurrency,true}]),
    C=#{ids=>Ids,scope=>Scope,routes=>Routes,pool=>Pool,plan=>Plan,limit=>Max,budget=>Budget,drain=>Drain},
    true=ready(C,now_ms()+2000),
    {ok,L}=ssl:listen(Port,[binary,{active,false},{ip,{127,0,0,1}},{reuseaddr,true},
        {backlog,32},{send_timeout,1000},{versions,['tlsv1.3']},{log_level,none},
        {certfile,filename:join(Secrets,"server.pem")},{keyfile,filename:join(Secrets,"server.key")}]),
    H2=Port>=19554 andalso Port=<19556 andalso Secrets=/=State andalso
        filelib:is_regular(filename:join([Root,"ebin","ternlo_h2.beam"])),
    case H2 of true->ok=ternlo_h2:start(Port,Secrets,C); false->ok end,
    {ok,Workers}=supervisor:start_link(?MODULE,{N,L,C}),
    log(#{event=>ready,workers=>N,pool_size=>Size,request_ms=>Budget,max_body=>Max,pid=>list_to_integer(os:getpid()),port=>Port,otp=>list_to_binary(erlang:system_info(otp_release))}),
    wait(Drain),
    log(#{event=>draining}),
    case H2 of true->cowboy:stop_listener(ternlo_h2); false->ok end,
    ssl:close(L),
    drain(Workers,now_ms()+Budget+2500),
    gen_server:stop(Workers,shutdown,infinity),
    gen_server:stop(Pool),
    log(#{event=>stopped}),file:delete(Drain).

ready(#{pool:=P,plan:=Plan,drain:=File},D) ->
    not filelib:is_regular(File) andalso ternlo_db:ready(ternlo_db:grant(P,Plan,[],false,D),D).
wait(Path) ->
    receive {'EXIT',_,_} -> error(component_exit)
    after 100 -> case filelib:is_regular(Path) of true->ok; false->wait(Path) end end.
drain(Pool,Until) ->
    case proplists:get_value(active,supervisor:count_children(Pool)) of
        0 -> ok;
        _ -> case now_ms()<Until of true -> timer:sleep(20),drain(Pool,Until);false->log(#{event=>drain_timeout}) end
    end.

init({N,L,C}) ->
    Children=[#{id=>I,start=>{?MODULE,start_link,[L,C]},restart=>transient,shutdown=>500}||I<-lists:seq(1,N)],
    {ok,{#{strategy=>one_for_one,intensity=>10,period=>10},Children}}.
start_link(L,C) -> {ok,spawn_link(?MODULE,accept,[L,C])}.
accept(L,C) ->
    case ssl:transport_accept(L) of
        {ok,S} ->
            try
                case ssl:handshake(S,2000) of {ok,T}->serve(T,C); _->ok end
            catch _:_ -> count(<<"transport_errors">>)
            after ssl:close(S,150) end,
            accept(L,C);
        {error,closed} -> ok;
        _ -> exit(listener_failed)
    end.

compile_routes(Routes,Scope) ->
    lists:foldl(fun({Method,Path,Perm,Handler},Acc) ->
        true=is_function(Handler,4),
        true=lists:member(Method,[<<"GET">>,<<"PUT">>,<<"POST">>,<<"PATCH">>,<<"DELETE">>]),
        true=lists:member(Perm,[<<"read">>,<<"write">>]),
        true=(Method=:= <<"GET">>)=:=(Perm=:= <<"read">>),
        Parts=[part(X)||X<-split_path(Path)],
        Keys=[K||{param,K}<-Parts],
        true=lists:member(Scope,Keys) andalso length(Keys)=:=length(lists:usort(Keys)),
        false=lists:any(fun({M,P,_,_,_})-> M=:=Method andalso overlaps(P,Parts) end,Acc),
        [{Method,Parts,Perm,Handler,Path}|Acc]
    end,[],Routes).

split_path(<<"/",Rest/binary>>) -> binary:split(Rest,<<"/">>,[global]);
split_path(_) -> throw(400).
part(B) ->
    case re:run(B,<<"\\A\\{([a-z][a-z0-9_]*)\\}\\z">>,[{capture,[1],binary}]) of
        {match,[K]} -> {param,K};
        _ -> match=re:run(B,<<"\\A[a-zA-Z0-9_-]+\\z">>,[{capture,none}]),B
    end.
overlaps([],[]) -> true;
overlaps([X|Xs],[Y|Ys]) -> (is_tuple(X) orelse is_tuple(Y) orelse X=:=Y) andalso overlaps(Xs,Ys);
overlaps(_,_) -> false.

match_path([],[],Acc)->Acc;
match_path([{param,K}|Xs],[B|Ys],Acc) ->
    require(re:run(B,<<"\\A(0|[1-9][0-9]{0,9})\\z">>,[{capture,none}])=:=match,400),
    match_path(Xs,Ys,Acc#{K=>binary_to_integer(B)});
match_path([B|Xs],[B|Ys],Acc) -> match_path(Xs,Ys,Acc).

h2_read(P,H,#{budget:=Budget}=C) ->
    put(parent,null),put(trace,ternlo_http:trace()),put(span,span_id()),
    try
        adopt(maps:get(<<"traceparent">>,H,none)),
        T=maps:get(<<"x-timeout-ms">>,H,integer_to_binary(Budget)),
        require(re:run(T,<<"^[1-9][0-9]{0,5}$">>,[{capture,none}])=:=match,400),
        dispatch(<<"GET">>,P,H,<<>>,h2,C,now_ms()+min(Budget,binary_to_integer(T)))
    catch throw:Status when is_integer(Status)->failure(Status); _:_ ->failure(500) end.

active(h2,_)->ok;
active(S,Mode)->ssl:setopts(S,[{active,Mode}]).

serve(S,#{budget:=Budget}=C) ->
    Start=now_ms(),
    put(route,null),put(parent,null),put(trace,ternlo_http:trace()),put(span,span_id()),
    {Code,Json}=try
        {Line,H,Rest}=ternlo_http:headers(S,Start+Budget,<<>>),
        require(maps:get(<<"host">>,H,<<>>)=/= <<>>,400),
        adopt(maps:get(<<"traceparent">>,H,none)),
        Timeout=maps:get(<<"x-timeout-ms">>,H,integer_to_binary(Budget)),
        require(re:run(Timeout,<<"\\A[1-9][0-9]{0,5}\\z">>,[{capture,none}])=:=match,400),
        D=Start+min(Budget,binary_to_integer(Timeout)),
        case binary:split(Line,<<" ">>,[global]) of
            [M,P,<<"HTTP/1.1">>] -> dispatch(M,P,H,Rest,S,C,D);
            _ -> throw(400)
        end
    catch throw:Status when is_integer(Status)->failure(Status); _:_ ->failure(500) end,
    Payload=case Code of 204 -> <<>>; _ -> Json end,
    Entity=case Code of 204 -> []; _ -> ["Content-Type: application/json\r\nContent-Length: ",integer_to_list(iolist_size(Payload)),"\r\n"] end,
    Extra=case Code of
        401 -> "WWW-Authenticate: Bearer\r\n";
        503 -> "Retry-After: 1\r\n";
        201 -> ["Location: ",get(location),"\r\n"];
        _ -> []
    end,
    Sent=ssl:send(S,["HTTP/1.1 ",integer_to_list(Code)," ",reason(Code),"\r\n",
        "Connection: close\r\nCache-Control: no-store\r\nX-Trace-Id: ",get(trace),
        "\r\nTraceparent: 00-",get(trace),"-",get(span),"-01\r\n",Entity,Extra,"\r\n",Payload]),
    Elapsed=now_ms()-Start,
    Bucket=if Elapsed=<1 -> <<"le_1">>;Elapsed=<5 -> <<"2_5">>;Elapsed=<20 -> <<"6_20">>;
              Elapsed=<100 -> <<"21_100">>;true -> <<"gt_100">> end,
    count(<<"http_ms_",Bucket/binary>>),
    add(<<"duration_ms_total">>,Elapsed),count(<<"requests">>),count(<<"status_",(integer_to_binary(Code))/binary>>),
    log(#{event=>http,trace_id=>get(trace),span_id=>get(span),parent=>get(parent),
          route=>get(route),status=>Code,duration_ms=>now_ms()-Start,sent=>Sent=:=ok}).

dispatch(<<"GET">>,<<"/ready">>,H,Rest,S,C,D) ->
    put(route,<<"ready">>),
    <<>>=ternlo_http:body(S,H,Rest,0,D),
    require(ready(C,D),503),{200,<<"{\"ready\":true}">>};
dispatch(M,P,H,Rest,S,#{ids:=Ids}=C,D) ->
    Id=authorize(maps:get(<<"authorization">>,H,none),Ids),
    Perms=maps:get(<<"permissions">>,Id),
    case {M,P} of
        {<<"GET">>,<<"/metrics">>} ->
            put(route,<<"metrics">>),
            require(lists:member(<<"metrics">>,Perms),403),
            <<>>=ternlo_http:body(S,H,Rest,0,D),
            Counters=maps:from_list(ets:tab2list(ternlo_metrics)),
            {Busy,Capacity}=gen_server:call(maps:get(pool,C),stats,500),
            {200,json:encode(Counters#{pool_busy=>Busy,pool_size=>Capacity,
                processes=>erlang:system_info(process_count),memory_bytes=>erlang:memory(total),
                run_queue=>erlang:statistics(run_queue)})};
        _ ->
            Parts=split_path(P),
            Matches=[R||R={_,Xs,_,_,_}<-maps:get(routes,C),overlaps(Xs,Parts)],
            require(Matches=/=[],404),
            {_,Pattern,Perm,Handler,Template}=case [R||R={Verb,_,_,_,_}<-Matches,Verb=:=M] of
                [R]->R; _->throw(405) end,
            put(route,Template),put(location,P),
            Params=match_path(Pattern,Parts,#{}),
            Resource=maps:get(maps:get(scope,C),Params),
            require(lists:member(Perm,Perms) andalso lists:member(Resource,maps:get(<<"resources">>,Id)),403),
            Body=case Perm of
                <<"read">> -> <<>>=ternlo_http:body(S,H,Rest,0,D),'JNull';
                _ ->
                    require(maps:get(<<"content-type">>,H,<<>>)=:= <<"application/json">>,415),
                    B=ternlo_http:body(S,H,Rest,maps:get(limit,C),D),
                    case ternlo_json:decode(B) of {ok,V}->V;_->throw(400) end
            end,
            Scope=[maps:get(<<"tenant">>,Id),Resource],
            Repo=ternlo_db:grant(maps:get(pool,C),maps:get(plan,C),Scope,Perm=:= <<"write">>,D),
            invoke(S,Handler,Repo,Params,Body,D)
    end.

authorize(<<"Bearer ",Token:64/binary>>,Ids) ->
    Hash=crypto:hash(sha256,Token),
    case [I||{T,I}<-Ids,crypto:hash_equals(T,Hash)] of [I]->I;_->throw(401) end;
authorize(_,_) -> throw(401).

invoke(S,Handler,Repo,Params,Body,D) ->
    Remaining=ternlo_http:remaining(D),
    Parent=self(),Trace=trace(),
    ok=active(S,once),
    {Pid,Ref}=spawn_monitor(fun()->
        {T,Span}=Trace,put(trace,T),put(span,Span),
        Parent!{self(),Handler(Repo,Params,Body,{deadline,D})}
    end),
    try
        receive
            {Pid,{ok,{Code,Value}}} when is_integer(Code),Code>=200,Code=<599 ->
                {ok,Json}=ternlo_json:encode(Value),{Code,Json};
            {Pid,{error,'InvalidRequest'}} -> throw(422);
            {Pid,{error,'Denied'}} -> throw(403);
            {Pid,{error,'TimedOut'}} -> throw(504);
            {Pid,{error,'OutcomeUnknown'}} -> throw(504);
            {Pid,{error,_}} -> throw(503);
            {'DOWN',Ref,process,Pid,_} -> throw(500);
            {ssl_closed,S} -> count(<<"cancelled">>),throw(408);
            {ssl_error,S,_} -> count(<<"cancelled">>),throw(408);
            {ssl,S,_} -> throw(400)
        after Remaining -> count(<<"deadlines">>),throw(504)
        end
    after
        exit(Pid,kill),demonitor(Ref,[flush]),active(S,false),
        receive {Pid,_}->ok after 0->ok end
    end.

now_ms()->erlang:monotonic_time(millisecond).
require(true,_)->ok; require(false,C)->throw(C).
count(K)->add(K,1).
add(K,Value)->ets:update_counter(ternlo_metrics,K,Value,{K,0}).
log(M)->io:put_chars([json:encode(M#{service=><<"ternlo_web">>,build=>persistent_term:get({?MODULE,build},null),time_ms=>erlang:system_time(millisecond)}),10]).
span_id()->binary:encode_hex(crypto:strong_rand_bytes(8),lowercase).
trace()->case get(trace) of undefined->{ternlo_http:trace(),span_id()};T->{T,get(span)} end.
adopt(none)->put(parent,null);
adopt(<<"00-",T:32/binary,"-",P:16/binary,"-",Flags:2/binary>>) ->
    require(re:run(<<T/binary,P/binary,Flags/binary>>,<<"\\A[0-9a-f]{50}\\z">>,[{capture,none}])=:=match
      andalso T=/=binary:copy(<<"0">>,32) andalso P=/=binary:copy(<<"0">>,16),400),
    put(trace,T),put(parent,P);
adopt(_)->throw(400).
span(Name,Start,Status) ->
    case get(trace) of
        undefined -> ok;
        T ->
            count(<<"queries">>),add(<<"query_us_total">>,erlang:monotonic_time(microsecond)-Start),
            log(#{event=>query,operation=>Name,trace_id=>T,parent=>get(span),span_id=>span_id(),
                  result=>Status,duration_us=>erlang:monotonic_time(microsecond)-Start})
    end.

failure(C) -> {C,json:encode(#{error=>case C of 504-> <<"outcome_unknown">>;_->reason(C) end})}.
reason(200)-><<"OK">>;
reason(201)-><<"Created">>;
reason(204)-><<"No Content">>;
reason(400)-><<"Bad Request">>;
reason(401)-><<"Unauthorized">>;
reason(403)-><<"Forbidden">>;
reason(404)-><<"Not Found">>;
reason(405)-><<"Method Not Allowed">>;
reason(408)-><<"Request Timeout">>;
reason(409)-><<"Conflict">>;
reason(413)-><<"Content Too Large">>;
reason(415)-><<"Unsupported Media Type">>;
reason(422)-><<"Unprocessable Content">>;
reason(431)-><<"Headers Too Large">>;
reason(503)-><<"Unavailable">>;
reason(504)-><<"Gateway Timeout">>;
reason(_)-><<"Server Error">>.
