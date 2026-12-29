%% Trusted hosts serialize export changes with serve/3. Exchange authenticates
%% the selected peer and supplies the bounded, protocol-specific wire codec.
-module(ternlo_discovery).
-export([remote/3, bind/2, lookup/3, call/4, serve/3]).

%% Remote<A> adapter. The transport validates the protocol and bounds both
%% exchanges by the caller's original deadline (or its publish policy).
remote(Name, Directory, Transport) ->
    fun(Message, Args, Limit) ->
        X = fun(Peer, Request) -> Transport(Peer, Request, Limit) end,
        try
            {ok, Ticket} = lookup(Directory(), Name, X),
            {ok, _} = call(Directory(), Ticket, {Message, Args}, X)
        catch _:_ -> {error, 'Unavailable'}
        end
    end.

bind(Generation, Pid) when is_integer(Generation), Generation > 0,
                           is_pid(Pid), node(Pid) =:= node() ->
    {Generation, crypto:strong_rand_bytes(16), Pid}.

lookup(Routes, Name, Exchange) when is_binary(Name) ->
    case maps:find(Name, Routes) of
        error -> {error, missing};
        {ok, {Peer, Gen}=Route} ->
            case exchange(Exchange, Peer, {lookup, Name, Gen}) of
                {ok, Token} when is_binary(Token), byte_size(Token) =:= 16 ->
                    {ok, {Name, Route, Token, atomics:new(1, [])}};
                {ok, _} -> {error, unavailable};
                Error -> Error
            end
    end.

%% Consume before I/O. Losing a response never authorizes another send.
call(Routes, {Name, {Peer, Gen}=Route, Token, Used}, Request, Exchange) ->
    case {atomics:exchange(Used, 1, 1), maps:find(Name, Routes)} of
        {0, {ok, Route}} -> exchange(Exchange, Peer, {call, Name, Gen, Token, Request});
        _ -> {error, stale}
    end.

exchange(Exchange, Peer, Request) ->
    try Exchange(Peer, Request) of
        {ok, _}=Result -> Result;
        {error, missing}=Error -> Error;
        {error, stale}=Error -> Error;
        _ -> {error, unavailable}
    catch _:_ -> {error, unavailable}
    end.

serve(Exports, {lookup, Name, Gen}, _) ->
    resolve(Exports, Name, Gen, fun(Token, _) -> {ok, Token} end);
serve(Exports, {call, Name, Gen, Expected, Request}, Dispatch) ->
    resolve(Exports, Name, Gen, fun
        (Token, Pid) when Token =:= Expected -> Dispatch(Pid, Request);
        (_, _) -> {error, stale}
    end).

resolve(Exports, Name, Gen, Use) ->
    case maps:find(Name, Exports) of
        {ok, {Gen, Token, Pid}} ->
            case is_process_alive(Pid) of
                true -> Use(Token, Pid);
                false -> {error, missing}
            end;
        {ok, _} -> {error, stale};
        error -> {error, missing}
    end.
