%% Input is data from the reviewed Lean probe. Only this disposable VM loads it.
Parent = self(),
Session = trace:session_create(lowering_check, Parent, []),
1 = trace:function(Session, {lowering,delta,2}, true, [local]),
1 = trace:function(Session, {lowering,guard_value,2}, true, [local]),
Run = fun({X,Expected,Calls}) ->
    Pid = spawn_link(fun() ->
        receive go -> Parent ! {self(),lowering:probe(X)} end,
        receive stop -> ok after 5000 -> error(no_stop) end
    end),
    1 = trace:process(Session,Pid,true,[call]),
    Pid ! go,
    Actual = receive {Pid,R} -> R after 3000 -> error(no_result) end,
    Ref = trace:delivered(Session,Pid),
    Collect = fun Loop(Acc) ->
        receive
            {trace,Pid,call,{lowering,F,[A,B]}} ->
                Item = iolist_to_binary(io_lib:format("~s(~B,~B)",[F,A,B])),
                Loop([Item|Acc]);
            {trace_delivered,Pid,Ref} -> lists:reverse(Acc)
        after 3000 -> error(no_trace) end
    end,
    Calls = Collect([]),
    Pid ! stop,
    case Expected of
        <<"Rejected">> -> {error,'Rejected'} = Actual, 42 = lowering:recover(X);
        _ -> N = binary_to_integer(Expected), {ok,N} = Actual, N = lowering:recover(X)
    end
end,
lists:foreach(Run,Input),
trace:session_destroy(Session),
halt(0).
