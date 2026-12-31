-module(sensor).
-export([alerts/1, decode/1]).

alerts(Rows) -> [{Seq,T-300} || {Seq,T} <- Rows, T >= 300].

decode(<<1,Seq:32,Temp:16/signed>>) -> {some,{Seq,Temp}};
decode(_) -> none.
