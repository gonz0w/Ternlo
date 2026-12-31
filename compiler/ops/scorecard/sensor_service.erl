%% Identical one-for-one OTP tree and closed-loop clients for every kernel.
-module(sensor_service).
-export([start/1, init/1, handle_call/3, batch/3]).

start(M) ->
    {ok,Sup}=supervisor:start_link(?MODULE,{tree,M}),
    [{decoder,Worker,worker,_}]=supervisor:which_children(Sup),
    {Sup,Worker}.

init({tree,M}) ->
    Child=#{id=>decoder,start=>{gen_server,start_link,[?MODULE,M,[]]}},
    {ok,{#{strategy=>one_for_one},[Child]}};
init(M) -> {ok,M}.

handle_call(B,_,M) ->
    Enter=now_ns(),
    {reply,{M:decode(B),Enter},M}.

now_ns() -> erlang:monotonic_time(nanosecond).

batch(Worker,Clients,Mode) ->
    Parent=self(),
    Frames=holdout_inputs:frames(),
    Pids=[spawn_link(fun() ->
        Parent!{self(),ready},
        receive go -> ok end,
        Samples=requests(256 div (8*Clients),Worker,Frames,[]),
        Parent!{self(),now_ns(),Samples}
    end) || _ <- lists:seq(1,Clients)],
    [receive {P,ready} -> ok after 5000 -> error(start_timeout) end || P <- Pids],
    Start=now_ns(),
    [P!go || P <- Pids],
    Results=[receive {P,End,S} -> {End,S} after 5000 -> error(timeout) end || P <- Pids],
    Elapsed=lists:max([T || {T,_} <- Results])-Start,
    All=lists:append([A || {_,A} <- Results]),
    256=length(All),
    case Mode of
        check -> ok;
        measure ->
            Times=lists:sort([D || {D,_} <- All]),
            Waits=lists:sort([W || {_,W} <- All]),
            {Elapsed,[lists:nth(I,Times) || I <- [128,244,254]]++[lists:nth(244,Waits)]}
    end.

requests(0,_,_,Acc) -> Acc;
requests(N,Worker,Frames,Acc) ->
    Next=lists:foldl(fun({B,Expected},A) ->
        Start=now_ns(),
        {Expected,Enter}=gen_server:call(Worker,B,5000),
        [{now_ns()-Start,Enter-Start}|A]
    end,Acc,Frames),
    requests(N-1,Worker,Frames,Next).
