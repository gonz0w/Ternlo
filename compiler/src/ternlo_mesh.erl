%% Closed protocol v1. No Erlang distribution, external terms or peer-selected code.
-module(ternlo_mesh).
-export([start/0,classify/4,owner/3,decode/1]).
-include_lib("kernel/include/file.hrl").
-define(LEASE,550).
-define(PORT,19653).
-define(TABLE,ternlo_peers).

start() ->
    try
        ["deploy",Dir,Text]=init:get_plain_arguments(),
        {ok,_}=application:ensure_all_started(ssl),
        false=erlang:is_alive(),
        Id=list_to_integer(Text)-19553,
        {ok,B}=file:read_file(filename:join(Dir,"mesh.json")),
        #{<<"nodes">>:=N,<<"generation">>:=G,<<"pins">>:=Pins}=json:decode(B),
        true=is_integer(N) andalso N>=1 andalso N=<3 andalso Id>=1 andalso Id=<N,
        true=is_integer(G) andalso G>0 andalso G<1 bsl 63,
        Ids=lists:seq(1,N),
        Pairs=[{maps:get(integer_to_binary(I),Pins),I}||I<-Ids],
        N=map_size(maps:from_list(Pairs)),
        Key=filename:join(Dir,"peer"++Text++".key"),
        {ok,#file_info{type=regular,mode=M}}=file:read_link_info(Key),
        0=M band 8#077,
        TLS=[binary,{active,false},{packet,4},{packet_size,128},{versions,['tlsv1.3']},
             {verify,verify_peer},{log_level,none},{send_timeout,250},{send_timeout_close,true},
             {certfile,filename:join(Dir,"peer"++Text++".pem")},{keyfile,Key},
             {cacertfile,filename:join(Dir,"mesh-ca.pem")}],
        {ok,L}=ssl:listen(?PORT+Id,[{ip,{127,0,0,1}},{reuseaddr,true},
                                    {fail_if_no_peer_cert,true}|TLS]),
        Host=ternlo_rt:open([supervisor,output]),
        {ok,{'Grants',Sup,_,_,_}}=ternlo_rt:grants(Host),
        ok=ternlo_rt:revoke(Host,output),
        {ok,Tree}='web.shard':boot(Sup),
        ?TABLE=ets:new(?TABLE,[named_table,public,set,{read_concurrency,true}]),
        C=#{id=>Id,n=>N,g=>G,dir=>Dir,tree=>Tree,tls=>TLS,pins=>maps:from_list(Pairs)},
        persistent_term:put(?MODULE,C),
        %% Fail the VM on a lost infrastructure process. The operator restarts
        %% only verified releases. Ordinary connection failures stay local.
        Main=self(),
        spawn_link(fun()->manage(Main,L,C,Ids) end)
    catch _:_ -> io:put_chars(<<"{\"event\":\"mesh_boot_failed\"}\n">>),halt(1) end,
    ternlo_web:start().

manage(Main,L,#{id:=Id}=C,Ids) ->
    process_flag(trap_exit,true),
    [spawn_link(fun()->accept(L,C) end)||_<-lists:seq(1,8)],
    [begin
        A=atomics:new(1,[]),
        P=spawn_link(fun()->connect(C,I,A) end),
        ets:insert(?TABLE,{{channel,I},P,A})
    end || I<-Ids,I=/=Id],
    status(Main,C,[]).

clock()->erlang:monotonic_time(millisecond).
left(D)->max(0,D-clock()).
isolated(#{dir:=Dir,id:=Id})->
    filelib:is_regular(filename:join(Dir,"isolate."++integer_to_list(Id))).
members(#{id:=Id}) ->
    Now=clock(),
    lists:sort([Id|[I||{{seen,I},T}<-ets:tab2list(?TABLE),Now-T<?LEASE]]).

status(Main,#{id:=Id,dir:=Dir,n:=N,g:=G}=C,Previous) ->
    Live=members(C),
    File=filename:join(Dir,"members."++integer_to_list(Id)),
    Data=#{pid=>list_to_integer(os:getpid()),id=>Id,live=>Live,generation=>G,
           quorum=>length(Live)>N div 2 andalso not isolated(C),time_ms=>erlang:system_time(millisecond),
           local=>counter(local),remote=>counter(remote),received=>counter(received)},
    case Live==Previous of
        true->ok;
        false->log(Data#{event=>membership})
    end,
    Tmp=File++"."++os:getpid(),
    ok=file:write_file(Tmp,json:encode(Data)),ok=file:rename(Tmp,File),
    receive
        {'EXIT',Main,_} -> ok;
        {'EXIT',_,_} -> halt(1)
    after 100->status(Main,C,Live) end.

counter(K)->ets:lookup_element(?TABLE,K,2,0).
inc(K)->ets:update_counter(?TABLE,K,1,{K,0}).
log(M)->io:put_chars([json:encode(M#{node_id=>maps:get(id,persistent_term:get(?MODULE)),
                                    time_ms=>erlang:system_time(millisecond)}),10]).

%% Highest-random-weight hashing. Only keys won by a departing node move.
owner(Tenant,Sensor,Live) ->
    {_,Id}=lists:max([{crypto:hash(sha256,<<"ternlo:actor:v1",Tenant:64,Sensor:32,I:8>>),I}||I<-Live]),Id.

%% Only an authorized pre-transaction write grant can bind this call.
%% No grant, database credentials or user token crosses a connection.
classify({db,_,_,[1,Sensor],true,Limit},Seq,T,{deadline,Requested})
  when is_integer(Sensor),Sensor>=7,Sensor=<9,is_integer(Seq),Seq>=0,Seq=<4294967295,
       is_integer(T),T>=-32768,T=<32767 ->
    try
        #{id:=Id,n:=N}=C=persistent_term:get(?MODULE),
        D=min(Limit,Requested),
        Live=members(C),
        true=length(Live)>N div 2 andalso not isolated(C),
        Target=owner(1,Sensor,Live),
        {Trace,Parent}=ternlo_web:trace(),
        Span=span(),
        Start=clock(),
        Result=case Target of
            Id -> inc(local),actor(C,Sensor,Seq,T,D);
            _ -> inc(remote),ask(Target,{Sensor,Seq,T,Trace,Span,D},D)
        end,
        log(#{event=>classify,owner=>Target,trace_id=>Trace,parent=>Parent,span_id=>Span,
              result=>element(1,Result),duration_ms=>clock()-Start}),
        Result
    catch _:_->{error,'Unavailable'} end;
classify(_,_,_,_)->{error,'Denied'}.

span()->binary:encode_hex(crypto:strong_rand_bytes(8),lowercase).
actor(#{tree:=Tree},Sensor,Seq,T,D) ->
    case 'web.shard':classify(Tree,Sensor,Seq,T,{deadline,D}) of
        {ok,B} when is_boolean(B)->{ok,B};
        {error,'TimedOut'}->{error,'TimedOut'};
        _->{error,'Unavailable'}
    end.

ask(I,Request,D)->
    [{{channel,I},P,A}]=ets:lookup(?TABLE,{channel,I}),
    case atomics:add_get(A,1,1) of
        N when N>32->atomics:sub(A,1,1),{error,'Overloaded'};
        _ ->
            try gen_server:call(P,Request,max(1,min(3000,left(D))))
            catch exit:_->{error,'TimedOut'} end
    end.

identify(S,#{pins:=Pins,id:=Id}) ->
    {ok,Der}=ssl:peercert(S),
    Peer=maps:get(binary:encode_hex(crypto:hash(sha256,Der),lowercase),Pins),
    true=Peer=/=Id,Peer.

accept(L,C) ->
    {ok,S}=ssl:transport_accept(L),
    try
        {ok,Sock}=ssl:handshake(S,1000),
        Peer=identify(Sock,C),
        incoming(Sock,Peer,C)
    catch _:_ -> ok
    after ssl:close(S,50) end,
    accept(L,C).

decode(<<1,1,Id,G:64,1:64,Sensor:32,Seq:32,T:16/signed,Ms:16,Trace:32/binary,Parent:16/binary>>)
  when Sensor>=7,Sensor=<9,Ms>=1,Ms=<3000,Id>=1,Id=<3 ->
    case re:run(<<Trace/binary,Parent/binary>>,<<"\\A[0-9a-f]{48}\\z">>,[{capture,none}]) of
        match->{Id,G,Sensor,Seq,T,Ms,Trace,Parent};
        _->invalid
    end;
decode(_)->invalid.

incoming(S,Peer,#{id:=Id,g:=G}=C) ->
    {ok,B}=ssl:recv(S,0,1500),
    false=isolated(C),
    Reply=case B of
        <<1,0,Peer,G:64>> ->
            case filelib:is_regular(filename:join(maps:get(dir,C),"withdraw."++integer_to_list(Id))) of
                true -> <<1,2,Id,G:64>>;
                false -> <<1,0,Id,G:64>>
            end;
        _ ->
            {Peer,G,Sensor,Seq,T,Ms,Trace,Parent}=decode(B),
            inc(received),
            Start=clock(),
            Result=actor(C,Sensor,Seq,T,Start+Ms),
            log(#{event=>actor,source=>Peer,trace_id=>Trace,parent=>Parent,span_id=>span(),
                  result=>element(1,Result),duration_ms=>clock()-Start}),
            case Result of {ok,true}-><<1,1,1>>; {ok,false}-><<1,1,0>>; _-><<1,1,2>> end
    end,
    ok=ssl:send(S,Reply),
    incoming(S,Peer,C).

connect(#{tls:=TLS}=C,I,A) ->
    try
        false=isolated(C),
        {ok,S}=ssl:connect({127,0,0,1},?PORT+I,[{server_name_indication,"localhost"}|TLS],600),
        try
            I=identify(S,C),
            ping(S,C,I),
            channel(S,C,I,A)
        after ssl:close(S,50) end
    catch _:_ -> ets:delete(?TABLE,{seen,I}) end,
    timer:sleep(100),
    connect(C,I,A).

ping(S,#{id:=Id,g:=G},I)->
    ok=ssl:send(S,<<1,0,Id,G:64>>),
    case ssl:recv(S,0,250) of
        {ok,<<1,0,I,G:64>>}->ets:insert(?TABLE,{{seen,I},clock()});
        {ok,<<1,2,I,G:64>>}->ets:delete(?TABLE,{seen,I});
        _->error(peer_down)
    end.

channel(S,#{id:=Id,g:=G}=C,I,A) ->
    false=isolated(C),
    case get(last_ping) of
        undefined -> put(last_ping,clock());
        Last -> case clock()-Last>=100 of
            true -> ping(S,C,I),put(last_ping,clock());
            false -> ok
        end
    end,
    receive
        {'$gen_call',From,{Sensor,Seq,T,Trace,Span,D}} ->
            try
                case min(3000,left(D)) of
                    0 -> gen_server:reply(From,{error,'TimedOut'});
                    Ms ->
                        ok=ssl:send(S,<<1,1,Id,G:64,1:64,Sensor:32,Seq:32,T:16/signed,Ms:16,Trace/binary,Span/binary>>),
                        {ok,<<1,1,Code>>}=ssl:recv(S,0,min(400,left(D))),
                        Reply=case Code of 1->{ok,true};0->{ok,false};2->{error,'Unavailable'} end,
                        gen_server:reply(From,Reply)
                end
            catch _:_ -> gen_server:reply(From,{error,'Unavailable'}),error(disconnected)
            after atomics:sub(A,1,1) end
    after 100 -> ok end,
    channel(S,C,I,A).
