-module('std.provider').
-export([issue/1, verify/1]).
issue(G) -> 'Elixir.Ternlo.LiveHandoff':issue(G).
verify(G) -> 'Elixir.Ternlo.LiveHandoff':verify(G).
