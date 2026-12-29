-module(ternlo_json).
-export([decode/1,encode/1,object/1,integer/1,string/1,array/1,boolean/1]).

decode(B) when is_binary(B),byte_size(B)=<65536 ->
    try
        Push=fun(K,V,Acc) -> false=maps:is_key(K,Acc),Acc#{K=>V} end,
        {Value,_,Rest}=json:decode(B,ok,#{object_start=>fun(_)->#{} end,
            object_push=>Push,object_finish=>fun(M,Old)->{M,Old} end}),
        <<>>=string:trim(Rest,both," \r\n\t"),
        {ok,tag(Value,0)}
    catch _:_ -> {error,'InvalidRequest'} end;
decode(_) -> {error,'InvalidRequest'}.

tag(_,D) when D>32 -> error(depth);
tag(null,_) -> 'JNull';
tag(B,_) when is_boolean(B) -> {'JBool',B};
tag(I,_) when is_integer(I) -> {'JInt',I};
tag(F,_) when is_float(F) -> {'JFloat',F};
tag(S,_) when is_binary(S) -> {'JString',S};
tag(X,D) when is_list(X) -> {'JArray',[tag(V,D+1)||V<-X]};
tag(M,D) -> {'JObject',maps:map(fun(_,V)->tag(V,D+1) end,M)}.

encode(V) ->
    try
        B=iolist_to_binary(json:encode(raw(V,0))),
        true=byte_size(B)=<65536,
        {ok,B}
    catch _:_ -> {error,'InvalidRequest'} end.

raw(_,D) when D>32 -> error(depth);
raw('JNull',_) -> null;
raw({'JObject',M},D) -> maps:map(fun(_,V)->raw(V,D+1) end,M);
raw({'JArray',X},D) -> [raw(V,D+1)||V<-X];
raw({'JString',S},_) when is_binary(S) -> S;
raw({'JInt',I},_) when is_integer(I) -> I;
raw({'JFloat',F},_) when is_float(F) -> F;
raw({'JBool',B},_) when is_boolean(B) -> B.

object({'JObject',V})->{some,V}; object(_)->none.
integer({'JInt',V})->{some,V}; integer(_)->none.
string({'JString',V})->{some,V}; string(_)->none.
array({'JArray',V})->{some,V}; array(_)->none.
boolean({'JBool',V})->{some,V}; boolean(_)->none.
