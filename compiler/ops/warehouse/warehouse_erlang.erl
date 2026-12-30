-module(warehouse_erlang).
-export([plan/5, recover/3]).

plan(P,D,N,A,H) when D>=0,D=<3,N>0,N=<10000,A>=0,H>=0,A+H=<120 ->
    case P of
        <<"debit">> when A<N -> {some,{false,A,<<"rejected">>}};
        <<"debit">> when D=:=0 -> {some,{true,A-N,<<"done">>}};
        <<"debit">> -> {some,{true,A-N,<<"credit">>}};
        <<"credit">> when D>0,A+H+N=<120 -> {some,{true,A+N,<<"done">>}};
        <<"credit">> when D>0 -> {some,{false,A,<<"refund">>}};
        <<"refund">> when D>0,H>=N -> {some,{true,A+N,<<"compensated">>}};
        _ -> none
    end;
plan(_,_,_,_,_) -> none.

recover(none,Rows,Head) when is_integer(Head),Head>=0 -> replay(0,{100,0},Rows,Head);
recover({some,{N,S}},Rows,Head) when is_integer(Head),is_integer(N),N>0,N rem 3=:=0,N=<Head ->
    replay(N,S,Rows,Head);
recover(_,_,_) -> none.

replay(N,S,[],N) -> {some,S};
replay(N,{A,H},[{Next,E}|Tail],Head) when Next=:=N+1,Next=<Head ->
    {X,Y}=delta(E),
    replay(Next,{A+X,H+Y},Tail,Head);
replay(_,_,_,_) -> none.

delta({'Debit',U}) -> {-U,0};
delta({'Credit',U}) -> {U,0};
delta({'Reserve',U}) -> {-U,U};
delta({'Refund',U}) -> {U,-U};
delta({'Release',U}) -> {0,-U}.
