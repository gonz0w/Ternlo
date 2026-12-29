-module(warehouse_http).
-export([start/0,init/2]).

start()->
    logger:set_primary_config(level,emergency),
    [Text]=init:get_plain_arguments(), Id=list_to_integer(Text),
    {ok,_}=application:ensure_all_started(cowboy),
    Host=ternlo_rt:open([supervisor,output]),
    {ok,{'Grants',Sup,_,_,_}}=ternlo_rt:grants(Host),
    ok=ternlo_rt:revoke(Host,output),
    {ok,Tree}='warehouse.stock':boot(Sup),
    C=ternlo_peer:start(Id,Tree,<<"stock">>,"warehouse.stock.ternlo.json",<<"Inventory">>),
    Peers={ternlo_peer:remote(C,Id rem 3+1),ternlo_peer:remote(C,(Id+1) rem 3+1)},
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

order(<<"balances">>,{A,B},D)->result('warehouse.stock':balances(A,B,D));
order(N,{A,_},D) when is_integer(N),N>=0,N=<10000 ->result('warehouse.stock':reserve(A,N,D)).
result({ok,Value})->#{value=>Value};
result({error,_})->#{error=><<"unknown outcome">>}.
