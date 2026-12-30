%% Trusted storage owners deliver committed rows only. No storage authority
%% is available to a generated initializer, reducer or snapshot function.
-module(ternlo_persistent).
-behaviour(gen_server).
-export([recover/6, recover_trace/6, snapshot/3, start_link/6, state/1, committed/3, stop/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-record(projection, {owner, monitor, key, reducer, every, head, state}).

snapshot(Every, N, State) when is_integer(N), N > 0, N rem Every =:= 0 ->
    {some, {N, State}};
snapshot(_, _, _) -> none.

%% Keep the untraced loop free of trace state and per-event bookkeeping.
recover(Init, Apply, Every, Base, Rows, Head) when is_integer(Head), Head >= 0 ->
    case Base of
        none -> replay(Apply, 0, Init(), Rows, Head);
        {some, {N, State}} when is_integer(N), N > 0, N =< Head, N rem Every =:= 0 ->
            replay(Apply, N, State, Rows, Head);
        _ -> none
    end;
recover(_, _, _, _, _, _) -> none.

replay(_, Head, State, [], Head) -> {some, State};
replay(Apply, N, State, [{Next, Event}|Tail], Head)
  when Next =:= N + 1, Next =< Head ->
    replay(Apply, Next, Apply(State, Event), Tail, Head);
replay(_, _, _, _, _) -> none.

recover_trace(Init, Apply, Every, Base, Rows, Head) ->
    recover(Init, Apply, Every, Base, Rows, Head, []).

recover(Init, Apply, Every, Base, Rows, Head, Trace) when is_integer(Head), Head >= 0 ->
    case Base of
        none -> replay(Apply, 0, Init(), Rows, Head, mark(0, <<"initial">>, Trace));
        {some, {N, State}} when is_integer(N), N > 0, N =< Head, N rem Every =:= 0 ->
            replay(Apply, N, State, Rows, Head, mark(N, <<"snapshot">>, Trace));
        _ -> finish(none, mark(0, <<"invalid_snapshot">>, Trace))
    end;
recover(_, _, _, _, _, _, Trace) -> finish(none, mark(0, <<"invalid_head">>, Trace)).

replay(_, Head, State, [], Head, Trace) -> finish({some, State}, Trace);
replay(Apply, N, State, [{Next, Event}|Tail], Head, Trace)
  when Next =:= N + 1, Next =< Head ->
    replay(Apply, Next, Apply(State, Event), Tail, Head, mark(Next, <<"applied">>, Trace));
replay(_, N, _, _, _, Trace) -> finish(none, mark(N, <<"invalid_sequence">>, Trace)).

%% Never include rejected input or reducer values in the decision stream.
mark(N, Decision, Trace) -> [{N, Decision}|Trace].

finish(Result, Trace) -> {Result, lists:reverse(Trace)}.

%% Reconstruct before linking so an incomplete stream never publishes a PID.
start_link(Init, Apply, Every, Base, Rows, Head) ->
    case recover(Init, Apply, Every, Base, Rows, Head) of
        none -> {error, invalid_history};
        {some, State} ->
            Key = make_ref(),
            Spec = #projection{owner=self(), key=Key, reducer=Apply,
                               every=Every, head=Head, state=State},
            case gen_server:start_link(?MODULE, Spec, []) of
                {ok, Pid} -> {ok, {Pid, Key}};
                Error -> Error
            end
    end.

state({Pid, Key}) -> gen_server:call(Pid, {Key, state}).
committed({Pid, Key}, Seq, Event) -> gen_server:call(Pid, {Key, {committed, Seq, Event}}).
stop({Pid, Key}) -> gen_server:call(Pid, {Key, stop}).

init(#projection{owner=Owner}=S) ->
    {ok, S#projection{monitor=monitor(process, Owner)}}.

handle_call({Key, Request}, {Owner, _}, #projection{owner=Owner, key=Key}=S) ->
    authorized(Request, S);
handle_call(_, _, S) -> {reply, {error, denied}, S}.

authorized(stop, S) -> {stop, normal, ok, S};
authorized(state, #projection{head=Head, state=State}=S) ->
    {reply, {Head, State}, S};
authorized({committed, Next, Event},
           #projection{reducer=Apply, every=Every, head=Head, state=State}=S)
  when Next =:= Head + 1 ->
    New = Apply(State, Event),
    {reply, {ok, snapshot(Every, Next, New)}, S#projection{head=Next, state=New}};
authorized(_, S) -> {reply, {error, invalid_history}, S}.

handle_cast(_, S) -> {noreply, S}.
handle_info({'DOWN', M, process, Owner, _}, #projection{monitor=M, owner=Owner}=S) ->
    {stop, normal, S};
handle_info(_, S) -> {noreply, S}.
