%% One explicitly exported supervisor child per private listener.
%% Names and wire codecs originate in the verified actor manifest.
-module(ternlo_peer).
-export([start/5,remote/2]).

start(Id,Tree,Child,Manifest,Actor)->
    {ok,B}=file:read_file(Manifest),
    #{<<"types">>:=Types}=json:decode(B),
    [Messages]=[Ms||#{<<"name">>:=Name,<<"messages">>:=Ms}<-Types,Name=:=Actor],
    Schema=maps:from_list([{maps:get(<<"name">>,M),M}||M<-Messages]),
    Fingerprint=binary:encode_hex(crypto:hash(sha256,json:encode([Actor,Messages]))),
    {ok,Config}=file:read_file("/srv/run/mesh.json"),
    #{<<"pins">>:=Pins,<<"generation">>:=Gen}=json:decode(Config),
    Key="/srv/run/peer"++integer_to_list(19553+Id),
    TLS=[binary,{active,false},{packet,4},{packet_size,8192},{versions,['tlsv1.3']},
         {verify,verify_peer},{log_level,none},{send_timeout,500},
         {certfile,Key++".pem"},{keyfile,Key++".key"},{cacertfile,"/srv/run/mesh-ca.pem"}],
    {ok,L}=ssl:listen(19918,[{ip,{10,14,0,Id}},{reuseaddr,true},{fail_if_no_peer_cert,true}|TLS]),
    C=#{id=>Id,tree=>Tree,child=>Child,tls=>TLS,pins=>Pins,schema=>Schema,tag=>[Gen,Fingerprint]},
    [spawn_link(fun()->accept(L,C) end)||_<-lists:seq(1,4)], C.

identify(S,#{pins:=Pins,id:=Id})->
    {ok,Der}=ssl:peercert(S),
    Pin=binary:encode_hex(crypto:hash(sha256,Der),lowercase),
    [Peer]=[binary_to_integer(K)||{K,V}<-maps:to_list(Pins),V=:=Pin],
    true=Peer=/=Id, Peer.

valid(<<"Int">>,N)->is_integer(N) andalso N>=-9223372036854775808 andalso N<9223372036854775808;
valid(<<"Byte">>,N)->is_integer(N) andalso N>=0 andalso N<256;
valid(<<"Bool">>,V)->is_boolean(V);
valid(<<"Float">>,V)->is_float(V);
valid(<<"String">>,V)->is_binary(V) andalso byte_size(V)=<1024;
valid(_,_) -> false.

%% Only manifest types select codecs. The peer cannot supply a type or atom.
codec(<<"(",Rest/binary>>) ->
    N=byte_size(Rest)-1, <<Inside:N/binary,")">>=Rest,
    {tuple,parts(Inside,0,[],[])};
codec(<<"List<",Rest/binary>>) ->
    N=byte_size(Rest)-1, <<Inside:N/binary,">">>=Rest,
    {list,codec(Inside)};
codec(T)->T.

parts(<<>>,0,A,Out)->lists:reverse([codec(list_to_binary(lists:reverse(A)))|Out]);
parts(<<", ",R/binary>>,0,A,Out)->
    parts(R,0,[],[codec(list_to_binary(lists:reverse(A)))|Out]);
parts(<<X,R/binary>>,Depth,A,Out)->
    D=case X of $(->1; $<->1; $)->-1; $>->-1; _->0 end,
    parts(R,Depth+D,[X|A],Out).

convert(out,{tuple,Ts},V) when is_tuple(V)->fields(out,Ts,tuple_to_list(V));
convert(in,{tuple,Ts},V) when is_list(V)->list_to_tuple(fields(in,Ts,V));
convert(Dir,{list,T},Vs) when is_list(Vs),length(Vs)=<128 ->[convert(Dir,T,V)||V<-Vs];
convert(_,T,V)->true=valid(T,V),V.

fields(Dir,Ts,Vs) -> [convert(Dir,T,V)||{T,V}<-lists:zip(Ts,Vs)].

check(Dir,C,Name,Args)->
    M=maps:get(Name,maps:get(schema,C)),
    Types=[codec(T)||T<-maps:get(<<"params">>,M)],
    {M,fields(Dir,Types,Args)}.

accept(L,C=#{tree:=Tree,child:=Child,tag:=Tag})->
    {ok,S}=ssl:transport_accept(L),
    try
        {ok,T}=ssl:handshake(S,1500),
        identify(T,C),
        {ok,B}=ssl:recv(T,0,1500),
        [Tag,Name,Args,Ms]=json:decode(B),
        true=is_integer(Ms) andalso Ms>0 andalso Ms=<3000,
        {M,Decoded}=check(in,C,Name,Args),
        {ok,Client}=ternlo_rt:resolve(Tree,Child),
        Reply=case maps:get(<<"mode">>,M) of
            <<"ask">> ->
                {ok,V}=ternlo_rt:ask(Client,Name,Decoded,ternlo_rt:deadline(Ms)),
                convert(out,codec(maps:get(<<"reply">>,M)),V);
            <<"on">> -> {ok,unit}=ternlo_rt:publish(Client,Name,Decoded),null
        end,
        ok=ssl:send(T,json:encode([Tag,Reply]))
    catch _:_ -> ok
    after ssl:close(S,100) end,
    accept(L,C).

left(D)->
    case D-erlang:monotonic_time(millisecond) of
        N when N>0 -> min(3000,N);
        _ -> throw(timeout)
    end.

remote(C=#{tls:=TLS,tag:=Tag},Peer) when Peer>=1,Peer=<3 ->
    fun(Name,Args,Limit)->
        {deadline,D}=case Limit of publish->ternlo_rt:deadline(1500);_->Limit end,
        try
            {M,Encoded}=check(out,C,Name,Args),
            {ok,S}=ssl:connect({10,14,0,Peer},19918,[{server_name_indication,"localhost"}|TLS],left(D)),
            try
                Peer=identify(S,C),
                Data=json:encode([Tag,Name,Encoded,left(D)]),
                true=iolist_size(Data)=<8192,
                ok=ssl:send(S,Data),
                {ok,B}=ssl:recv(S,0,left(D)),
                [Tag,V]=json:decode(B),
                case Limit of
                    publish when V=:=null -> {ok,unit};
                    _ -> {ok,convert(in,codec(maps:get(<<"reply">>,M)),V)}
                end
            after ssl:close(S,100) end
        catch throw:timeout->{error,'TimedOut'}; _:_->{error,'Unavailable'} end
    end.
