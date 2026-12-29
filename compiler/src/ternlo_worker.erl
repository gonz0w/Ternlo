%% Locked integer worker broker. Host code never loads package modules.
-module(ternlo_worker).
-behaviour(gen_server).
-export([open/1, stop/1, call/4]).
-export([init/1,handle_call/3,handle_cast/2,handle_info/2]).

open({Image,Workers}) when is_binary(Image),is_map(Workers) ->
    Key=make_ref(),
    Gate=atomics:new(1,[]),
    {ok,P}=gen_server:start_link(?MODULE,{Key,Image,Workers},[]),
    {packages,P,Key,Gate}.

stop({packages,P,_,_}) ->
    try gen_server:stop(P,normal,8000) catch exit:_ -> exit(P,kill) end.

call({packages,P,K,Gate},Name,X,{deadline,D})
  when is_binary(Name),byte_size(Name)=<48,is_integer(X),
       X>=-9223372036854775808,X=<9223372036854775807 ->
    case atomics:compare_exchange(Gate,1,0,1) of
        ok ->
            try gen_server:call(P,{K,Name,X,D},infinity)
            catch exit:_ -> {error,'Unavailable'}
            after atomics:put(Gate,1,0) end;
        _ -> {error,'Overloaded'}
    end;
call(_,_,_,_) -> {error,'Denied'}.

init({Key,Image,Workers}) ->
    {ok,{Key,Image,Workers,32}}.

handle_call({K,Name,X,Until},_,{K,Image,Workers,N}=State) ->
    case maps:find(Name,Workers) of
        error -> {reply,{error,'Denied'},State};
        {ok,_} when N=:=0 -> {reply,{error,'Overloaded'},State};
        {ok,{Code,Hash}} when is_binary(Code),byte_size(Code)>0,byte_size(Code)=<4096 ->
            Result=case crypto:hash(sha256,Code) of
                Hash ->
                    try invoke(Image,Code,X,min(clock_ms()+5000,Until))
                    catch _:_ -> {error,'Unavailable'} end;
                _ -> {error,'Denied'}
            end,
            {reply,Result,{K,Image,Workers,N-1}};
        _ -> {reply,{error,'Denied'},State}
    end;
handle_call(_,_,S) -> {reply,{error,'Denied'},S}.
handle_cast(_,S) -> {noreply,S}.
handle_info(_,S) -> {noreply,S}.

clock_ms() -> erlang:monotonic_time(millisecond).
remaining(Until) ->
    case Until-clock_ms() of
        N when N>0 -> N;
        _ -> throw(timeout)
    end.

invoke(Image,Code,X,Until) ->
    match=re:run(Image,<<"\\Asha256:[0-9a-f]{64}\\z">>,[{capture,none}]),
    Docker=os:find_executable("docker"),
    true=is_list(Docker),
    Nonce=crypto:strong_rand_bytes(8),
    Name="ternlo-"++binary_to_list(binary:encode_hex(Nonce,lowercase)),
    Args=["run","--pull=never","--rm","--network=none","--read-only",
          "--cap-drop=ALL","--pids-limit=1","--memory=32m","--memory-swap=32m",
          "--cpus=0.5","--security-opt=no-new-privileges","--user=65534:65534",
          "--log-driver=none","--name",Name,"-i",binary_to_list(Image)],
    case clock_ms() < Until of
        false -> {error,'TimedOut'};
        true ->
            Port=launch(Docker,Args),
            try
                <<"TLW1">>=frame(Port,4,Until,<<>>),
                remaining(Until),
                true=port_command(Port,<<"RUN1",Nonce/binary,X:64/signed,(byte_size(Code)):16,Code/binary>>),
                <<"OUT1",Nonce:8/binary,Y:64/signed>>=frame(Port,20,Until,<<>>),
                receive
                    {Port,{exit_status,0}} -> remaining(Until), {ok,Y};
                    {Port,_} -> throw(invalid)
                after remaining(Until) -> throw(timeout)
                end
            catch
                throw:timeout -> cleanup(Port,Docker,Name),{error,'TimedOut'};
                _:_ -> cleanup(Port,Docker,Name),{error,'Unavailable'}
            end
    end.

%% One local daemon, no shell expansion, volume mounts, image pulls or
%% package-controlled arguments. Diagnostics never include worker bytes.
launch(Docker,Args) ->
    open_port({spawn_executable,Docker},[binary,exit_status,use_stdio,stderr_to_stdout,
        {args,["--host=unix:///var/run/docker.sock"|Args]},
        {env,[{"DOCKER_CONTEXT",false},{"DOCKER_HOST",false},{"DOCKER_DEFAULT_PLATFORM",false}]}]).

frame(_,N,_,Acc) when byte_size(Acc)=:=N -> Acc;
frame(P,N,D,Acc) ->
    receive
        {P,{data,B}} when byte_size(B)+byte_size(Acc)=<N -> frame(P,N,D,<<Acc/binary,B/binary>>);
        {P,_} -> throw(invalid)
    after remaining(D) -> throw(timeout)
    end.

cleanup(Port,Docker,Name) ->
    close_port(Port),
    P=launch(Docker,["rm","--force",Name]),
    receive {P,{exit_status,_}} -> ok after 1500 -> close_port(P) end.
close_port(P) -> try port_close(P) catch error:badarg -> ok end.
