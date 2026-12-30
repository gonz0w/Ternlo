%% The only host call the compiled synthetic member can make.
-module('std.provider').
-export([verify/1]).
verify(Grant) -> 'Elixir.Ternlo.CheckedOTP':verify(Grant).
