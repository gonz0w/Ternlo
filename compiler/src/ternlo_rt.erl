%% Trusted local runtime. No registered names, distribution or package loading.
-module(ternlo_rt).
-export([open/1, grants/1, revoke/2, stop/1, run/2, start/2, resolve/2, close/1,
         deadline/1, publish/3, ask/4, line/2, worker/5]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

%% Only the launcher keeps the owner reference. Each delegated scope has a
%% separate reference. The broker serializes output and revocation.
open(Allowed) ->
    Owner = make_ref(),
    {ok, Pid} = gen_server:start_link(?MODULE, {host,self(),Owner,Allowed}, []),
    {Pid,Owner}.

grants({P,K}) -> gen_server:call(P,{grants,K}).
revoke({P,K},Scope) -> gen_server:call(P,{revoke,K,Scope},infinity).
stop({P,K}) -> gen_server:call(P,{stop,K},infinity).

run(Module, Allowed) ->
    Host = open(Allowed),
    try
        case grants(Host) of
            {ok,G} -> Module:main(G);
            Error -> Error
        end
    catch _:_ -> {error,application_fault}
    after stop(Host) end.

start({supervisor,P,K},Spec) -> control(P,{start,K,Spec}).
close({tree,P,Id}) -> control(P,{close,Id}).
resolve({tree,P,Id},Name) -> control(P,{resolve,Id,Name}).
line({output,P,K},Text) -> control(P,{line,K,Text}).

control(P,Op) ->
    try gen_server:call(P,Op,infinity)
    catch exit:_ -> {error,'Unavailable'} end.

deadline(Ms) -> {deadline,clock_ms()+Ms}.
clock_ms() -> erlang:monotonic_time(millisecond).

publish(Client,Msg,Args) ->
    case reserve(Client) of
        {ok,P} ->
            gen_server:cast(P,{Msg,Args}),
            {ok,unit};
        Error -> Error
    end.

ask(Client,Msg,Args,{deadline,Until}) ->
    case Until =< clock_ms() of
        true -> {error,'TimedOut'};
        false ->
            case reserve(Client) of
                {ok,P} -> request(P,Msg,Args,Until);
                Error -> Error
            end
    end.

%% Finite OTP calls use reply aliases. A timeout never releases the slot
%% early. Only the worker can finish or discard an admitted request.
request(P,Msg,Args,Until) ->
    Remaining = min(16#ffffffff,max(0,Until-clock_ms())),
    try gen_server:call(P,{Msg,Args,Until},Remaining) of
        Reply ->
            case clock_ms() < Until of
                true -> Reply;
                false -> {error,'TimedOut'}
            end
    catch
        exit:{timeout,_} -> {error,'TimedOut'};
        exit:_ -> {error,'Unavailable'}
    end.

reserve({instance,Table,Name,Pid,Slots}) ->
    try ets:lookup(Table,Name) of
        [{Name,Pid,Slots}] ->
            case is_process_alive(Pid) of
                true -> take_slot(Pid,Slots);
                false -> {error,'Unavailable'}
            end;
        _ -> {error,'Unavailable'}
    catch error:badarg -> {error,'Unavailable'} end.

take_slot(Pid,Slots) ->
    case atomics:get(Slots,1) of
        0 -> {error,'Overloaded'};
        N ->
            case atomics:compare_exchange(Slots,1,N,N-1) of
                ok -> {ok,Pid};
                _ -> take_slot(Pid,Slots)
            end
    end.

init({host,Parent,Owner,Allowed}) ->
    process_flag(trap_exit,true),
    Grant = fun(S) ->
        case lists:member(S,Allowed) of true -> make_ref(); false -> denied end
    end,
    Input = ternlo_resource:open(proplists:get_value(input,Allowed)),
    Packages = case proplists:get_value(packages,Allowed) of
        undefined -> denied;
        Config -> ternlo_worker:open(Config)
    end,
    {ok,#{input=>Input,packages=>Packages,parent=>Parent,owner=>Owner,supervisor=>Grant(supervisor),
          output=>Grant(output),lines=>64,trees=>#{}}};
init({tree,Host,Ref,{{Strategy,Max,Seconds,Capacity,Shutdown},Specs}}) ->
    %% Only the supervisor may publish a replacement. The directory dies
    %% with this tree and each replacement has a fresh credit counter.
    Table = ets:new(instances,[protected,set]),
    Host ! {directory,Ref,Table},
    Flags = #{strategy=>Strategy,intensity=>Max,period=>Seconds},
    Children = [#{id=>Id,start=>{?MODULE,worker,[Table,Id,M,A,Capacity]},
                  restart=>permanent,shutdown=>Shutdown} || {Id,M,A} <- Specs],
    {ok,{Flags,Children}};
init({actor,Module,Actor,Slots}) ->
    {module,Mod} = code:ensure_loaded(Module),
    State = invoke(Mod,Actor,<<"init">>,[]),
    {ok,{actor,Mod,Actor,Slots,State}}.

worker(Table,Id,M,A,C) ->
    Slots = atomics:new(1,[]),
    atomics:put(Slots,1,C),
    case gen_server:start_link(?MODULE,{actor,M,A,Slots},[{timeout,2000}]) of
        {ok,P} ->
            ets:insert(Table,{Id,P,Slots}),
            {ok,P};
        Error -> Error
    end.

invoke(Mod,Actor,Msg,Args) ->
    F = binary_to_existing_atom(<<"$",Actor/binary,"$",Msg/binary>>,utf8),
    apply(Mod,F,Args).

handle_cast({Msg,Args},{actor,M,A,Slots,State}) ->
    {next,New} = invoke(M,A,Msg,[State|Args]),
    atomics:add(Slots,1,1),
    {noreply,{actor,M,A,Slots,New}}.

handle_call({Msg,Args,Until},_,{actor,M,A,Slots,State}=S) ->
    case clock_ms() < Until of
        true ->
            {reply,Value,New} = invoke(M,A,Msg,[State|Args]),
            atomics:add(Slots,1,1),
            {reply,{ok,Value},{actor,M,A,Slots,New}};
        false ->
            atomics:add(Slots,1,1),
            {reply,{error,'TimedOut'},S}
    end;
handle_call({grants,K},_,#{owner:=K,supervisor:=Sup,output:=Out}=S)
  when is_reference(Sup),is_reference(Out) ->
    {reply,{ok,{'Grants',{supervisor,self(),Sup},{output,self(),Out},maps:get(input,S),maps:get(packages,S)}},S};
handle_call({revoke,K,input},_,#{owner:=K,input:=Input}=S) ->
    ternlo_resource:stop(Input),{reply,ok,S#{input:=denied}};
handle_call({revoke,K,packages},_,#{owner:=K,packages:=Pkg}=S) ->
    stop_packages(Pkg),{reply,ok,S#{packages:=denied}};
handle_call({revoke,K,output},_,#{owner:=K}=S) ->
    {reply,ok,S#{output:=denied}};
handle_call({revoke,K,supervisor},_,#{owner:=K}=S) ->
    shutdown(S),
    {reply,ok,S#{supervisor:=denied,trees:=#{}}};
handle_call({stop,K},_,#{owner:=K}=S) -> {stop,normal,ok,S};
handle_call({line,K,Text},_,#{output:=K,lines:=N}=S)
  when is_reference(K),N>0,is_binary(Text),byte_size(Text)=<1024 ->
    case re:run(Text,<<"[[:cntrl:]]">>,[{capture,none}]) of
        nomatch ->
            ok = io:put_chars([unicode:characters_to_list(Text),10]),
            {reply,{ok,unit},S#{lines:=N-1}};
        _ -> denied(S)
    end;
handle_call({start,K,Spec},_,#{supervisor:=K,trees:=Trees}=S) when is_reference(K) ->
    case valid(Spec) andalso map_size(Trees)<4 of
        false -> {reply,{error,'InvalidPolicy'},S};
        true ->
            Id = make_ref(),
            case supervisor:start_link(?MODULE,{tree,self(),Id,Spec}) of
                {ok,Pid} ->
                    Table = receive {directory,Id,T} -> T end,
                    {reply,{ok,{tree,self(),Id}},S#{trees:=Trees#{Id=>{Pid,Table}}}};
                _ -> {reply,{error,'Unavailable'},S}
            end
    end;
handle_call({resolve,Id,Name},_,#{trees:=Trees}=S) ->
    Result = case maps:find(Id,Trees) of
        {ok,{Sup,T}} ->
            try ets:lookup(T,Name) of
                [{Name,P,Slots}] when is_pid(P) ->
                    case is_process_alive(Sup) andalso is_process_alive(P) of
                        true -> {ok,{instance,T,Name,P,Slots}};
                        false -> {error,'Unavailable'}
                    end;
                _ -> {error,'Unavailable'}
            catch error:badarg -> {error,'Unavailable'} end;
        error -> {error,'Unavailable'}
    end,
    {reply,Result,S};
handle_call({close,Id},_,#{trees:=Trees}=S) ->
    case maps:take(Id,Trees) of
        {Tree,Rest} -> close_tree(Tree), {reply,{ok,unit},S#{trees:=Rest}};
        error -> {reply,{error,'Unavailable'},S}
    end;
handle_call(_,_,S) -> denied(S).

denied(S) -> {reply,{error,'Denied'},S}.

valid({{Strategy,Max,Secs,Cap,Shutdown},Specs}) ->
    lists:member(Strategy,[one_for_one,one_for_all,rest_for_one])
    andalso is_integer(Max) andalso Max>=0 andalso Max=<10
    andalso is_integer(Secs) andalso Secs>=1 andalso Secs=<60
    andalso is_integer(Cap) andalso Cap>=1 andalso Cap=<1024
    andalso is_integer(Shutdown) andalso Shutdown>=1 andalso Shutdown=<5000
    andalso is_list(Specs) andalso length(Specs)>0 andalso length(Specs)=<16;
valid(_) -> false.

handle_info({'EXIT',Parent,_},#{parent:=Parent}=S) -> {stop,normal,S};
handle_info({'EXIT',Pid,_},#{trees:=Trees}=S) ->
    Keep = maps:filter(fun
        (_,{P,_}) when P=:=Pid -> false;
        (_,_) -> true
    end,Trees),
    {noreply,S#{trees:=Keep}};
handle_info(_,S) -> {noreply,S}.

close_tree({P,_}) ->
    try gen_server:stop(P,shutdown,infinity) catch exit:_ -> ok end.
shutdown(#{trees:=Trees}) -> maps:foreach(fun(_,Tree)->close_tree(Tree) end,Trees).
stop_packages(denied) -> ok;
stop_packages(Pkg) -> ternlo_worker:stop(Pkg).
terminate(_,#{trees:=_,input:=Input,packages:=Pkg}=S) ->
    ternlo_resource:stop(Input),stop_packages(Pkg),shutdown(S);
terminate(_,_) -> ok.
