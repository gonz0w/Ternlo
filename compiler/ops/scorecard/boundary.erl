-module(boundary).
-export([plan/5, recover/3, counter/3]).

plan(P,D,N,A,H) when D>=0,D=<3,N>0,N=<10000,A>=0,H>=0,A+H=<120 ->
    case P of
        <<"debit">> ->
            Next = case D of 0 -> <<"done">>; _ -> <<"credit">> end,
            case 'warehouse.transfer':permitted('Debit',A,H,N) of
                true -> {some,{true,A-N,Next}};
                false -> {some,{false,A,<<"rejected">>}}
            end;
        <<"credit">> when D>0 ->
            case 'warehouse.transfer':permitted('Credit',A,H,N) of
                true -> {some,{true,A+N,<<"done">>}};
                false -> {some,{false,A,<<"refund">>}}
            end;
        <<"refund">> when D>0 ->
            case 'warehouse.transfer':permitted('Refund',A,H,N) of
                true -> {some,{true,A+N,<<"compensated">>}};
                false -> none
            end;
        _ -> none
    end;
plan(_,_,_,_,_) -> none.

recover(Base,Rows,Head) ->
    ternlo_persistent:recover(fun() -> {100,0} end, fun step/2, 3, Base, Rows, Head).

step({A,H},E) ->
    {X,Y}='warehouse.events':deltas(E),
    {A+X,H+Y}.

counter(Base,Rows,Head) ->
    ternlo_persistent:recover(fun() -> 0 end, fun(A,B) -> A+B end, 3, Base, Rows, Head).
