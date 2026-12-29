-module(durable_http).
-export([start/0,init/2]).

start()->
    logger:set_primary_config(level,emergency),
    [Text,Schema]=init:get_plain_arguments(), Id=list_to_integer(Text),
    {ok,_}=application:ensure_all_started(cowboy),
    Host=ternlo_rt:open([supervisor,output]),
    {ok,{'Grants',Sup,_,_,_}}=ternlo_rt:grants(Host),
    ok=ternlo_rt:revoke(Host,output),
    {ok,Tree}='warehouse.ledger':boot(Sup),
    C=ternlo_peer:start(Id,Tree,<<"stock">>,"warehouse.ledger.ternlo.json",<<"Inventory">>),
    Store=warehouse_store:start(Id,Schema,Tree),
    Peers={Store,ternlo_peer:remote(C,Id rem 3+1)},
    Root="/srv/run/secrets/",
    {ok,Token}=file:read_file(Root++"writer.token"),
    Auth=crypto:hash(sha256,["Bearer ",string:trim(Token)]),
    Routes=cowboy_router:compile([{'_',[{"/orders",?MODULE,{Auth,Peers}}]}]),
    Opts=[{ip,{127,0,0,1}},{port,19917},{versions,['tlsv1.3']},
          {certfile,Root++"server.pem"},{keyfile,Root++"server.key"}],
    {ok,_}=cowboy:start_tls(?MODULE,#{socket_opts=>Opts,max_connections=>8,num_acceptors=>2},
       #{env=>#{dispatch=>Routes},protocols=>[http2],max_concurrent_streams=>4,idle_timeout=>5000}),
    file:write_file("ready",os:getpid()),
    receive after 600000->halt() end.

init(Req,{Auth,Peers}) ->
    Got=crypto:hash(sha256,cowboy_req:header(<<"authorization">>,Req,<<>>)),
    case {crypto:hash_equals(Got,Auth),cowboy_req:version(Req),cowboy_req:method(Req),
          cowboy_req:header(<<"content-type">>,Req)} of
        {true,'HTTP/2',<<"POST">>,<<"application/x-ndjson">>}->
            R=cowboy_req:stream_reply(200,#{<<"content-type">>=><<"application/x-ndjson">>},Req),
            try stream(R,Peers,<<>>,0,erlang:monotonic_time(millisecond)+15000)
            catch _:_ -> cowboy_req:stream_body(<<"{\"error\":\"invalid or incomplete stream\"}\n">>,fin,R) end,
            {ok,R,undefined};
        _->{ok,cowboy_req:reply(403,Req),undefined}
    end.

stream(R,Peers,Tail,Count,D)->
    true=D>erlang:monotonic_time(millisecond),
    {Mode,B,R1}=cowboy_req:read_body(R,#{length=>256,period=>100,timeout=>2000}),
    true=byte_size(B)=<4096,
    Lines=binary:split(<<Tail/binary,B/binary>>,<<"\n">>,[global]),
    {Complete,[Rest]}=lists:split(length(Lines)-1,Lines),
    N=Count+length(Complete),
    true=N=<64 andalso byte_size(Rest)=<64,
    lists:foreach(fun(Line)->
        true=D>erlang:monotonic_time(millisecond) andalso byte_size(Line)=<64,
        Response=order(json:decode(Line),Peers,{deadline,min(D,erlang:monotonic_time(millisecond)+2500)}),
        ok=cowboy_req:stream_body([json:encode(Response),10],nofin,R1)
    end,Complete),
    case Mode of
        more -> stream(R1,Peers,Rest,N,D);
        ok -> <<>>=Rest, cowboy_req:stream_body(<<>>,fin,R1)
    end.

order([<<"preview">>,N],{_,Peer},D) when is_integer(N),N>=0,N=<120 ->
    case 'warehouse.ledger':preview(Peer,{100,0,-N},D) of
        {ok,{Approved,Stock}}->#{approved=>Approved,stock=>Stock};
        _->#{error=><<"unavailable">>}
    end;
order([<<"stock">>,Depot],{C,_},_) when is_integer(Depot),Depot>=1,Depot=<3 ->
    case warehouse_store:stock(C,Depot) of
        {ok,[{A,H,S,T,O}]}->#{available=>A,held=>H,snapshot=>S,tail=>T,owner=>O};
        _->#{error=><<"unavailable">>}
    end;
order([<<"status">>,K],{C,_},_) when is_integer(K),K>0 ->
    case warehouse_store:status(C,K) of
        {ok,[{P,R,W}]}->#{phase=>P,result=>R,worker=>W};
        {ok,[]}->#{error=><<"missing">>};
        _->#{error=><<"unavailable">>}
    end;
order([K,A,B,U],{C,_},_) when is_integer(K),K>0,K<9223372036854775808,
    is_integer(A),A>=1,A=<3,is_integer(B),B>=0,B=<3,A=/=B,is_integer(U),U>0,U=<10000 ->
    case warehouse_store:submit(C,K,A,B,U) of
        {ok,[Phase]}->#{phase=>Phase};
        _->#{error=><<"unknown outcome">>}
    end;
order(_,_,_)->#{error=><<"invalid command">>}.
