%% Decimal values retain their scale. No floating-point intermediate.
-module(ternlo_decimal).
-export([add/2,sub/2,mul/2,neg/1,compare/2,equal/2,scale/1,divide/4]).

pow10(0) -> 1;
pow10(N) ->
    Half=pow10(N div 2),
    case N rem 2 of 0 -> Half*Half; 1 -> Half*Half*10 end.

align({'$decimal',A,X},{'$decimal',B,Y}) ->
    Scale=max(X,Y),
    {A*pow10(Scale-X),B*pow10(Scale-Y),Scale}.

add(A,B) ->
    {Left,Right,S}=align(A,B),
    {'$decimal',Left+Right,S}.
neg({'$decimal',A,X}) -> {'$decimal',-A,X}.
sub(A,B) -> add(A,neg(B)).
mul({'$decimal',A,X},{'$decimal',B,Y}) when X+Y=<4096 ->
    {'$decimal',A*B,X+Y};
mul(_,_) -> error(decimal_scale_limit).
scale({'$decimal',_,S}) -> S.
compare(A,B) ->
    {Left,Right,_}=align(A,B),
    Left-Right.

%% Equality on comparable composites must use the same numeric rules.
equal(A,B) when A =:= B -> true;
equal({'$decimal',_,_}=A,{'$decimal',_,_}=B) -> compare(A,B)=:=0;
equal([A|As],[B|Bs]) -> equal(A,B) andalso equal(As,Bs);
equal(A,B) when is_tuple(A),is_tuple(B) -> equal(tuple_to_list(A),tuple_to_list(B));
equal(A,B) when is_map(A),is_map(B),map_size(A)=:=map_size(B) ->
    maps:fold(fun(K,V,Ok) -> Ok andalso maps:is_key(K,B) andalso equal(V,maps:get(K,B)) end,true,A);
equal(A,B) -> A==B.

divide({'$decimal',A,X},{'$decimal',B,Y},S,Mode)
  when S>=0,S=<4096,B=/=0,(Mode=:= <<"half_even">> orelse Mode=:= <<"toward_zero">>) ->
    Shift=Y+S-X,
    N=abs(A)*pow10(max(Shift,0)),
    D=abs(B)*pow10(max(-Shift,0)),
    Q=N div D,
    Twice=2*(N rem D),
    Round=Mode=:= <<"half_even">> andalso (Twice>D orelse (Twice=:=D andalso Q rem 2=:=1)),
    Magnitude=case Round of true -> Q+1; false -> Q end,
    Signed=case (A<0) xor (B<0) of true -> -Magnitude; false -> Magnitude end,
    {some,{'$decimal',Signed,S}};
divide(_,_,_,_) -> none.
