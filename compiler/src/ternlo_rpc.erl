%% Host adapter for exported ask messages. One exact, pre-bound capability per
%% listener. A network packet cannot select a module, tree, child or function.
-module(ternlo_rpc).
-export([contract/4,encode/2,decode/2,listen/5,ask/5,ask_many/5,encode_many/2,decode_many/2]).

contract(#{<<"types">>:=Types,<<"module">>:=Module},Tree,Child,Message) ->
    [Children]=[L || #{<<"name">>:=Name,<<"children">>:=L}<-Types, Name=:=Tree],
    [Actor]=[A || #{<<"actor">>:=A,<<"name">>:=C}<-Children,C=:=Child],
    [Methods]=[Ms || #{<<"name">>:=A,<<"messages">>:=Ms}<-Types,A=:=Actor],
    [{Params,Reply}]=[{P,R} || #{<<"name">>:=M,<<"mode">>:=<<"ask">>,<<"params">>:=P,
                                <<"reply">>:=R}<-Methods,M=:=Message],
    true=length(Params)=<16,
    true=lists:all(fun(T)->supported(T,0) end,[Reply|Params]),
    Hash=crypto:hash(sha256,json:encode([1,Module,Tree,Child,Actor,Message,Params,Reply])),
    {Hash,Child,Message,Params,Reply}.

supported(<<"List<",Tail/binary>>,Depth) when Depth<3,byte_size(Tail)>1 ->
    N=byte_size(Tail)-1,
    case Tail of <<Inner:N/binary,">">> -> supported(Inner,Depth+1); _ -> false end;
supported(T,_) -> lists:member(T,[<<"Bool">>,<<"Int">>,<<"String">>]).

value(<<"List<",Tail/binary>>,V) ->
    N=byte_size(Tail)-1,
    <<Inner:N/binary,">">>=Tail,
    is_list(V) andalso length(V)=<64 andalso lists:all(fun(X)->value(Inner,X) end,V);
value(<<"Int">>,V) -> is_integer(V) andalso V>=-9223372036854775808 andalso V=<9223372036854775807;
value(<<"Bool">>,V) -> is_boolean(V);
value(<<"String">>,V) -> is_binary(V) andalso byte_size(V)=<1024 andalso unicode:characters_to_binary(V)=:=V.

encode({Hash,_,_,Params,_},Args) ->
    true=is_list(Args) andalso length(Args)=:=length(Params),
    true=lists:all(fun({T,V})->value(T,V) end,lists:zip(Params,Args)),
    Frame=iolist_to_binary([Hash,json:encode(Args)]),
    true=byte_size(Frame)=<4096, Frame.

decode({Hash,_,_,_,_}=C,<<Hash:32/binary,Payload/binary>>=Frame) when byte_size(Frame)=<4096 ->
    Args=json:decode(Payload),
    Frame=encode(C,Args),Args.

%% The entire batch is validated before the first dispatch. Ordered, non-atomic
%% asks share one deadline. Transport errors never cause an automatic replay.
encode_many({Hash,_,_,_,_}=C,Calls) when is_list(Calls),length(Calls)>0,length(Calls)=<16 ->
    [encode(C,Args)||Args<-Calls],
    Frame=iolist_to_binary([Hash,json:encode(Calls)]),
    true=byte_size(Frame)=<4096,Frame.

decode_many({Hash,_,_,_,_}=C,<<Hash:32/binary,Payload/binary>>=Frame) when byte_size(Frame)=<4096 ->
    Calls=json:decode(Payload),
    Frame=encode_many(C,Calls),Calls.

%% The caller supplies the CA and local key pair. Require both chain validation
%% and a peer-specific leaf pin. The socket carries exactly one request.
options(Tls) ->
    [binary,{packet,4},{packet_size,4100},{active,false},{verify,verify_peer},
     {versions,['tlsv1.3']},{send_timeout,500},{send_timeout_close,true},
     {certfile,maps:get(cert,Tls)},{keyfile,maps:get(key,Tls)},{cacertfile,maps:get(ca,Tls)}].

verify(S,#{peer:=Pin}) ->
    {ok,Der}=ssl:peercert(S),
    Pin=crypto:hash(sha256,Der),ok.

listen(IP,Port,Tls,Tree,Contract) ->
    {ok,L}=ssl:listen(Port,[{ip,IP},{reuseaddr,true},{fail_if_no_peer_cert,true}|options(Tls)]),
    [spawn_link(fun()->accept(L,Tls,Tree,Contract) end)||_<-lists:seq(1,4)],
    {ok,L}.

accept(L,Tls,Tree,{_,Child,Message,_,Reply}=C) ->
    case ssl:transport_accept(L) of
        {ok,S} ->
            try
                {ok,Peer}=ssl:handshake(S,1000),
                ok=verify(Peer,Tls),
                {ok,Request}=ssl:recv(Peer,0,1000),
                {Ms,Calls}=case Request of
                    <<0:16,M:16,Frame/binary>> -> {M,decode_many(C,Frame)};
                    <<M:16,Frame/binary>> -> {M,[decode(C,Frame)]}
                end,
                true=Ms>0 andalso Ms=<3000,
                Deadline=ternlo_rt:deadline(Ms),
                {ok,Instance}=ternlo_rt:resolve(Tree,Child),
                Results=lists:map(fun(Args)->
                    {ok,V}=ternlo_rt:ask(Instance,Message,Args,Deadline),
                    true=value(Reply,V),V
                end,Calls),
                Body=json:encode(Results),
                true=iolist_size(Body)=<4096,
                ok=ssl:send(Peer,Body)
            catch _:_ -> ok
            after ssl:close(S,50) end,
            accept(L,Tls,Tree,C);
        {error,closed}->ok
    end.

ask(Where,Tls,C,Args,D) ->
    case exchange(Where,Tls,C,[Args],D,single) of
        {ok,[V]}->{ok,V};
        Error->Error
    end.

ask_many(Where,Tls,C,Calls,D) -> exchange(Where,Tls,C,Calls,D,batch).

exchange({IP,Port},Tls,{_,_,_,_,Reply}=C,Calls,{deadline,D},Mode) ->
    Left=fun()->Ms=min(3000,D-erlang:monotonic_time(millisecond)),
                case Ms>0 of true->Ms;false->throw(expired) end end,
    try
        {Prefix,Request}=case Mode of
            batch->{<<0:16>>,encode_many(C,Calls)};
            single->{<<>>,encode(C,hd(Calls))}
        end,
        {ok,S}=ssl:connect(IP,Port,options(Tls),Left()),
        try
            ok=verify(S,Tls),
            ok=ssl:send(S,<<Prefix/binary,(Left()):16,Request/binary>>),
            {ok,B}=ssl:recv(S,0,Left()),
            Values=json:decode(B),
            true=length(Values)=:=length(Calls),
            true=lists:all(fun(V)->value(Reply,V) end,Values),
            Left(),{ok,Values}
        after ssl:close(S,50) end
    catch throw:expired->{error,'TimedOut'};
          error:{badmatch,{error,timeout}}->{error,'TimedOut'};
          _:_->{error,'Unavailable'} end.
