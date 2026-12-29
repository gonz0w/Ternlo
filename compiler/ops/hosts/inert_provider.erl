%% Synthetic observation only. No OTP broker, provider state or real commit.
-module('std.provider').
-export([verify/1]).

verify(G) ->
    Calls = case get(ternlo_inert_receipt) of
        undefined -> 1;
        #{calls := N} -> N + 1
    end,
    {Receipt, Result} = case {Calls, erase(ternlo_inert_slot)} of
        {1, {G, Until}} when is_reference(G) ->
            case erlang:monotonic_time(millisecond) < Until of
                true -> {observed, {ok, unit}};
                false -> {invalid, {error, 'Rejected'}}
            end;
        _ -> {invalid, {error, 'Rejected'}}
    end,
    put(ternlo_inert_receipt, #{argument => G, calls => Calls,
                                observed => Result, receipt => Receipt}),
    Result.
