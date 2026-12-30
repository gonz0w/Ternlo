-module('std.provider').
-export([issue/1, verify/1]).
issue(G) -> 'Elixir.Ternlo.CheckedHandoff':issue(G).
verify(G) -> 'Elixir.Ternlo.CheckedHandoff':verify(G).
