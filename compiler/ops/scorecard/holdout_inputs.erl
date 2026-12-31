%% Frozen sensor stream, wire frames and independent expected results.
-module(holdout_inputs).
-export([frames/0, batch/0, check/1]).

frames() ->
    [{<<1,0:32,-32768:16>>, {some,{0,-32768}}},
     {<<1,42:32,300:16>>, {some,{42,300}}},
     {<<1,16#ffffffff:32,32767:16>>, {some,{16#ffffffff,32767}}},
     {<<1,300:32,-1:16>>, {some,{300,-1}}},
     {<<>>, none}, {<<2,42:32,300:16>>, none},
     {<<1,42:32,0>>, none}, {<<1,42:32,300:16,0>>, none}].

batch() ->
    {lists:append([[{I,-10},{I,299},{I,300},{I,415}] || I <- lists:seq(1,32)]),
     lists:append([[{I,0},{I,115}] || I <- lists:seq(1,32)])}.

check(M) ->
    {Rows,Expected}=batch(),
    Expected=M:alerts(Rows),
    []=M:alerts([]),
    lists:foreach(fun({B,R}) -> R=M:decode(B) end,frames()).
