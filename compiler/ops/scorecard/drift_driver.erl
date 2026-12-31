%% One VM per arm. Keep the two published drivers intact for comparison.
-module(drift_driver).
-export([run/3,check/0,setup/0]).

setup() ->
    Source=erlang:system_info(os_monotonic_time_source),
    #{schedulers=>erlang:system_info(schedulers),
      online=>erlang:system_info(schedulers_online),
      emulator=>erlang:system_info(emu_flavor),
      clock=>proplists:get_value(clock_id,Source),
      resolution=>proplists:get_value(used_resolution,Source),
      warp=>erlang:system_info(time_warp_mode)}.

run(Arm,Id,Run) ->
    1=erlang:system_info(schedulers_online),
    io:format("[~s,",[json:encode(#{arm=>Arm,setup=>setup()})]),
    case Arm of
        original -> score_driver:run(Id,Run,measure);
        mixed -> holdout_driver:run(Id,Run,measure);
        _ ->
            Samples=control(Arm,Id-1+Run,measure),
            io:format("~s",[json:encode(#{guest=>Id,run=>Run,samples=>Samples,
                      erts=>list_to_binary(erlang:system_info(version)),
                      otp=>list_to_binary(erlang:system_info(otp_release))})])
    end,
    io:format("]~n").

check() ->
    1=maps:get(online,setup()),
    [one,two]=drain(collector(),[one,two]),
    ok=control(stream,0,check),
    ok=control(fresh,0,check).

collector() ->
    spawn_link(fun() -> collect([]) end).

collect(Acc) ->
    receive
        {done,Pid} -> Pid!{self(),lists:reverse(Acc)};
        {batch,Rows} -> collect([Rows|Acc])
    end.

drain(Pid,Rows) ->
    Pid!{batch,Rows},
    Pid!{done,self()},
    receive {Pid,Result} -> lists:append(Result) after 5000 -> error(drain_timeout) end.

%% Only the current round stays in the measuring process. The sink returns
%% all rows after the last batch, outside every timed interval.
stream(Pid,Cs,Offset,29) ->
    drain(Pid,holdout_driver:round(Cs,Offset+29));
stream(Pid,Cs,Offset,R) ->
    Pid!{batch,holdout_driver:round(Cs,Offset+R)},
    stream(Pid,Cs,Offset,R+1).

control(stream,Offset,Mode) ->
    Cs=holdout_driver:cases(),
    try
        [holdout_driver:check(C,K,N) || C <- Cs,{K,N} <- holdout_driver:work()],
        case Mode of
            check -> ok;
            measure ->
                [holdout_driver:round(Cs,R) || R <- lists:seq(0,2)],
                stream(collector(),Cs,Offset,0)
        end
    after
        [ok=gen_server:stop(maps:get(tree,C)) || C <- Cs]
    end;
control(fresh,Offset,Mode) ->
    Cs=recovery_bench:cases(recovery_bench:languages()),
    [fresh_round(Cs,R,check) || R <- lists:seq(0,2)],
    case Mode of
        check -> ok;
        measure ->
            [fresh_round(Cs,R,measure) || R <- lists:seq(0,2)],
            lists:append([fresh_round(Cs,Offset+R,measure) || R <- lists:seq(0,29)])
    end.

fresh_round(Cs,R,Mode) ->
    {A,B}=lists:split(R rem 3,Cs),
    [isolated(maps:with([language,K],C),K,N,Mode) ||
        {K,N} <- [{cold,128},{snapshot,16384}], C <- B++A].

%% Copy just the selected closure into a new process. No prior samples,
%% client messages or setup costs form part of its measured interval.
isolated(C,K,N,Mode) ->
    Parent=self(),
    Pid=spawn_link(fun() ->
        Result=case Mode of
            check -> holdout_driver:check(C,K,N);
            measure -> holdout_driver:sample(C,K,N)
        end,
        Parent!{self(),Result}
    end),
    receive {Pid,Value} -> Value after 5000 -> error(batch_timeout) end.
