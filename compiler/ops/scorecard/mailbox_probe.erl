%% Untimed diagnostic. Never consume exits in a live supervisor or caller.
-module(mailbox_probe).
-export([check/0]).

check() ->
    {trap_exit,Default}=process_info(self(),trap_exit),
    Trapping=probe(true),
    {0,_,_}=Plain=probe(false),
    io:format("eval_traps=~p trapping=~p plain=~p~n",[Default,Trapping,Plain]),
    ok.

probe(Trap) ->
    Parent=self(),
    {Pid,Ref}=spawn_monitor(fun() ->
        process_flag(trap_exit,Trap),
        Cs=holdout_driver:cases(),
        try
            %% One check, three warmups and thirty rounds of identical client
            %% fanout. Keep neither prior rows nor any timing samples.
            lists:foreach(fun(_) ->
                [holdout_driver:check(C,K,N) || {K,N} <- holdout_driver:work(),
                                                  C <- Cs]
            end,lists:seq(1,34)),
            erlang:yield(),
            Before=memory(),
            Count=drain(0),
            After=memory(),
            Parent!{self(),{Count,Before,After}}
        after
            [ok=gen_server:stop(maps:get(tree,C)) || C <- Cs]
        end
    end),
    receive
        {'DOWN',Ref,process,Pid,normal} ->
            receive {Pid,Result} -> Result after 0 -> error(missing_report) end;
        {'DOWN',Ref,process,Pid,Reason} -> error(Reason)
    after 10000 -> error(probe_timeout)
    end.

memory() ->
    true=erlang:garbage_collect(),
    {memory,Bytes}=process_info(self(),memory),
    Bytes.

drain(N) ->
    receive
        {'EXIT',_,normal} -> drain(N+1);
        _ -> error(unexpected_message)
    after 0 -> N
    end.
