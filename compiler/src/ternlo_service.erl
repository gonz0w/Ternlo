%% Trusted host for the M7 reading service. Only loopback and the one
%% operator-selected local PostgreSQL socket are reachable from this profile.
-module(ternlo_service).
-behaviour(supervisor).
-export([start/0,init/1,log/1,ready/2,refresh/2]).

start() ->
    logger:set_primary_config(level,emergency),
    try
        {ok,_}=application:ensure_all_started(ssl),
        false=erlang:is_alive(),
        non_existing=code:which(elixir),
        [Mode,State,PortText|Args]=init:get_plain_arguments(),
        Port=list_to_integer(PortText),
        true=Port>=1024 andalso Port=<65535,
        {ok,Raw}=file:read_file(filename:join(State,"api.token")),
        Token=string:trim(Raw),
        match=re:run(Token,<<"\\A[0-9a-f]{64}\\z">>,[{capture,none}]),
        case {Mode,Args} of
            {"serve",[]} -> run(State,Port,Token);
            {"get",[Seq]} ->
                Client=ternlo_remote:client(State,Port,Token),
                show('service.readings':remote_get(Client,list_to_integer(Seq),ternlo_rt:deadline(3000)));
            {"put",[Seq,T]} ->
                Client=ternlo_remote:client(State,Port,Token),
                show('service.readings':remote_put(Client,list_to_integer(Seq),list_to_integer(T),ternlo_rt:deadline(3000)))
        end,
        halt(0)
    catch _:_ -> log(#{event=>startup_or_client_error}),halt(1) end.

show({ok,{some,T}}) -> log(#{event=>remote_get,tenths=>T});
show({ok,none}) -> log(#{event=>remote_get,status=>404});
show({ok,Status}) -> log(#{event=>remote_put,status=>Status});
show({error,E}) -> log(#{event=>remote_failure,reason=>E}),halt(1).

log(Fields) -> io:put_chars([json:encode(Fields#{time_ms=>erlang:system_time(millisecond)}),10]).

run(State,Port,Token) ->
    process_flag(trap_exit,true),
    Root=filename:dirname(filename:dirname(code:which(?MODULE))),
    SQL=maps:from_list([begin
        {ok,Q}=file:read_file(filename:join([Root,"sql",atom_to_list(N)++".sql"])),{N,Q}
    end || N <- [insert,get,latest,check]]),
    Repo={repo,filename:join(State,".s.PGSQL.55437"),SQL,1,7},
    {ok,unit}=ternlo_pg:check(Repo,ternlo_rt:deadline(2000)),
    Host=ternlo_rt:open([supervisor,output]),
    try
        {ok,{'Grants',Sup,_,_,_}}=ternlo_rt:grants(Host),
        {ok,Tree}='service.readings':boot(Sup),
        Drain=filename:join(State,"drain."++os:getpid()),
        C=#{repo=>Repo,tree=>Tree,token=>Token,drain=>Drain},
        {ok,_}=refresh(C,ternlo_rt:deadline(2000)),
        {ok,L}=ssl:listen(Port,[binary,{active,false},{ip,{127,0,0,1}},
              {reuseaddr,true},{backlog,32},{packet,raw},{send_timeout,1000},
              {versions,['tlsv1.3']},{log_level,none},
              {certfile,filename:join(State,"server.pem")},{keyfile,filename:join(State,"server.key")}]),
        {ok,Pool}=supervisor:start_link(?MODULE,{L,C}),
        log(#{event=>ready,port=>Port,otp=>list_to_binary(erlang:system_info(otp_release)),
              pid=>list_to_integer(os:getpid()),protocol=>1}),
        wait(C,Pool,Host),
        log(#{event=>draining}),
        ssl:close(L),
        drain(Pool,erlang:monotonic_time(millisecond)+5000),
        gen_server:stop(Pool,shutdown,infinity),
        {ok,unit}=ternlo_rt:close(Tree),
        file:delete(Drain),
        log(#{event=>stopped})
    after ternlo_rt:stop(Host) end.

init({L,C}) ->
    Children=[#{id=>N,start=>{ternlo_http,start_link,[L,C]},restart=>transient,shutdown=>500}
              || N <- lists:seq(1,8)],
    {ok,{#{strategy=>one_for_one,intensity=>8,period=>10},Children}}.

wait(#{drain:=Path}=C,Pool,{Parent,_}=Host) ->
    receive
        {'EXIT',Pool,_} -> error(pool_failed);
        {'EXIT',Parent,_} -> error(host_failed)
    after 100 ->
        case filelib:is_regular(Path) of
            true -> ok;
            false -> wait(C,Pool,Host)
        end
    end.

drain(Pool,Until) ->
    case proplists:get_value(active,supervisor:count_children(Pool)) of
        0 -> ok;
        _ -> case erlang:monotonic_time(millisecond)<Until of
            true -> timer:sleep(20),drain(Pool,Until);
            false -> log(#{event=>drain_timeout})
        end
    end.

ready(#{drain:=File,repo:=Repo,tree:=Tree},D) ->
    not filelib:is_regular(File) andalso
    ternlo_pg:check(Repo,D)=:={ok,unit} andalso
    case ternlo_rt:resolve(Tree,<<"latest">>) of
        {ok,P} -> element(1,ternlo_rt:ask(P,<<"Read">>,[],D))=:=ok;
        _ -> false
    end.

%% Rehydrate after a restart. The database is authoritative. Send and ask
%% use the same instance, so a stale client cannot target a replacement.
refresh(#{repo:=Repo,tree:=Tree},D) ->
    case ternlo_pg:latest(Repo,D) of
        {ok,{some,Reading}} ->
            case ternlo_rt:resolve(Tree,<<"latest">>) of
                {ok,P} ->
                    case ternlo_rt:publish(P,<<"Publish">>,[Reading]) of
                        {ok,unit} -> ternlo_rt:ask(P,<<"Read">>,[],D);
                        E -> E
                    end;
                E -> E
            end;
        Other -> Other
    end.
