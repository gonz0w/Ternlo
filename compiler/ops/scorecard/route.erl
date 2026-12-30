-module(route).
-export([choose/2, profile/0]).

choose(1,L) when L<50 -> {some,1};
choose(1,L) when L>=90 -> {some,2};
choose(2,_) -> {some,3};
choose(_,_) -> none.

profile() ->
    Inputs=[{1,49,{some,1}},{1,50,none},{1,90,{some,2}},{2,0,{some,3}},{0,0,none}],
    [begin
         F=fun() -> lists:foreach(fun({C,L,Expected}) -> Expected=M:choose(C,L) end,Inputs) end,
         ok=F(),
         score_driver:profile(#{language=>Name,route=>F},route,4096,length(Inputs))
     end || {Name,M} <- [{ternlo,'bench.route'},{elixir,'Elixir.Route'},{erlang,route}]].
