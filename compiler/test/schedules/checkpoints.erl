%% The independent oracle folds digits as text. Reordering changes the result.
Rows = [{1,1},{2,2},{3,3},{4,4},{5,5},{6,6}],
Fold = fun(Xs) -> list_to_integer([$0 | [$0 + D || {_,D} <- Xs]]) end,
Init = fun() -> 0 end,
Step = fun(S,D) -> S*10 + D end,
Check = fun(Base,Tail,Head,Want,Trace) ->
    Want = 'durable.counter':counter_recover(Base,Tail,Head),
    Want = ternlo_persistent:recover(Init,Step,3,Base,Tail,Head),
    {Want,Trace} = 'durable.counter':counter_recover_trace(Base,Tail,Head),
    {Want,Trace} = ternlo_persistent:recover_trace(Init,Step,3,Base,Tail,Head)
end,
Initial = {0,<<"initial">>},
Snapshot = {3,<<"snapshot">>},
Invalid = fun(N) -> {N,<<"invalid_sequence">>} end,
Applied = fun(N) -> {N,<<"applied">>} end,
Check(none,[],0,{some,0},[Initial]),
lists:foreach(fun(Pos) ->
    {Prefix,Tail} = lists:split(Pos,Rows),
    {Base,Begin} = case Pos of
        0 -> {none,Initial};
        _ -> {{some,{Pos,Fold(Prefix)}},{Pos,<<"snapshot">>}}
    end,
    Check(Base,Tail,6,{some,Fold(Rows)},[Begin | [Applied(N) || {N,_} <- Tail]])
end,[0,3,6]),

CP = {some,{3,123}},
Check(CP,[{5,5}],5,none,[Snapshot,Invalid(3)]),
Check(CP,[{4,4},{4,4}],5,none,[Snapshot,Applied(4),Invalid(4)]),
Check(CP,[{4,4}],5,none,[Snapshot,Applied(4),Invalid(4)]),
Check(CP,[{4,4}],3,none,[Snapshot,Invalid(3)]),
lists:foreach(fun(Base) ->
    Check(Base,[],3,none,[{0,<<"invalid_snapshot">>}])
end,[{some,{2,12}},{some,{6,123456}},{some,{3.0,123}}]),
%% A syntactically valid snapshot can still contain false state.
Check({some,{3,999}},[{4,4}],4,{some,9994},[Snapshot,Applied(4)]),

%% Interrupt the host between journal commit and projection notification.
%% The last durable checkpoint remains at 3. No uncommitted proposal is visible.
Start = fun 'durable.counter':'$Counter$start_link'/3,
{ok,Live} = Start(none,[],0),
{ok,none} = ternlo_persistent:committed(Live,1,1),
{ok,none} = ternlo_persistent:committed(Live,2,2),
{ok,CP} = ternlo_persistent:committed(Live,3,3),
{3,123} = ternlo_persistent:state(Live),
ok = ternlo_persistent:stop(Live),
{error,invalid_history} = Start(CP,[],4),
{ok,Restored} = Start(CP,[{4,4}],4),
{4,1234} = ternlo_persistent:state(Restored),
{error,invalid_history} = ternlo_persistent:committed(Restored,4,4),
{4,1234} = ternlo_persistent:state(Restored),
ok = ternlo_persistent:stop(Restored),
halt(0).
