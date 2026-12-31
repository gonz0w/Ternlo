-module('std.provider').
-export([issue/1, verify/1, rotate/1, logout/1]).
issue(G) -> 'Elixir.Ternlo.LiveLifecycle':issue(G).
verify(G) -> 'Elixir.Ternlo.LiveLifecycle':verify(G).
rotate(G) -> 'Elixir.Ternlo.LiveLifecycle':rotate(G).
logout(G) -> 'Elixir.Ternlo.LiveLifecycle':logout(G).
