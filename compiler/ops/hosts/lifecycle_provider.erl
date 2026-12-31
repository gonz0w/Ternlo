-module('std.provider').
-export([issue/1, verify/1, rotate/1, logout/1]).
issue(G) -> 'Elixir.Ternlo.CheckedLifecycle':issue(G).
verify(G) -> 'Elixir.Ternlo.CheckedLifecycle':verify(G).
rotate(G) -> 'Elixir.Ternlo.CheckedLifecycle':rotate(G).
logout(G) -> 'Elixir.Ternlo.CheckedLifecycle':logout(G).
