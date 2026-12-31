%% Keep the frozen scorecard and fresh recovery in their own VMs.
-module(final_driver).
-export([run/3,check/0]).

run(Arm,Id,Run) ->
    Meta=#{guest=>Id,run=>Run,arm=>Arm,setup=>drift_driver:setup(),
           erts=>list_to_binary(erlang:system_info(version)),
           otp=>list_to_binary(erlang:system_info(otp_release))},
    case Arm of
        profile ->
            io:format("[~s,",[json:encode(Meta)]),
            score_driver:run(Id,Run,profile),
            io:format("]~n");
        sensors ->
            Rows=sensors(Id-1+Run,measure),
            io:format("[~s,~s]~n",[json:encode(Meta),json:encode(Rows)])
    end.

check() -> []=sensors(0,check), ok.

%% This monitored process never traps client exits. The evaluation process
%% receives the completed rows and keeps them off the measurement heap.
sensors(Offset,Mode) ->
    Parent=self(),
    {Pid,Ref}=spawn_monitor(fun() ->
        {trap_exit,false}=process_info(self(),trap_exit),
        Cs=holdout_driver:cases(),
        Work=[{K,N} || {K,N} <- holdout_driver:work(), K=/=cold, K=/=snapshot],
        try
            [holdout_driver:check(C,K,N) || {K,N} <- Work,C <- Cs],
            case Mode of
                check -> ok;
                measure ->
                    [batch(Cs,Work,R) || R <- lists:seq(0,2)],
                    lists:foreach(fun(R) ->
                        Parent!{self(),batch(Cs,Work,Offset+R)}
                    end,lists:seq(0,29))
            end,
            {message_queue_len,0}=process_info(self(),message_queue_len)
        after
            [ok=gen_server:stop(maps:get(tree,C)) || C <- Cs]
        end
    end),
    gather(Pid,Ref,[]).

batch(Cs,Work,R) ->
    {A,B}=lists:split(R rem 3,Cs),
    [holdout_driver:sample(C,K,N) || {K,N} <- Work,C <- B++A].

gather(Pid,Ref,Acc) ->
    receive
        {Pid,Rows} -> gather(Pid,Ref,[Rows|Acc]);
        {'DOWN',Ref,process,Pid,normal} -> lists:append(lists:reverse(Acc));
        {'DOWN',Ref,process,Pid,Reason} -> error(Reason)
    after 10000 -> error(sensor_timeout)
    end.
