%% Optional private HTTP/2 read listener. Reuse the application's authorization,
%% scope, deadline, pool and checked handler. No new network capability in user code.
-module(ternlo_h2).
-export([start/3,init/2]).

start(Port,Secrets,C) ->
    {ok,_}=application:ensure_all_started(cowboy),
    Dispatch=cowboy_router:compile([{'_',[{"/[...]",?MODULE,C}]}]),
    Socket=[{ip,{127,0,0,1}},{port,Port+300},{versions,['tlsv1.3']},
        {certfile,filename:join(Secrets,"server.pem")},
        {keyfile,filename:join(Secrets,"server.key")}],
    {ok,_}=cowboy:start_tls(?MODULE,#{socket_opts=>Socket,num_acceptors=>2,max_connections=>8},
        #{env=>#{dispatch=>Dispatch},protocols=>[http2],max_concurrent_streams=>8,
          idle_timeout=>5000,request_timeout=>3000}),
    ok.

init(Req,C) ->
    {Status,Payload}=case {cowboy_req:version(Req),cowboy_req:method(Req),cowboy_req:has_body(Req)} of
        {'HTTP/2',<<"GET">>,false}->
            ternlo_web:h2_read(cowboy_req:path(Req),cowboy_req:headers(Req),C);
        _->{405,<<"{}">>}
    end,
    Reply=case {Status,cowboy_req:header(<<"accept">>,Req)} of
        {200,<<"application/x-ndjson">>}->
            case json:decode(iolist_to_binary(Payload)) of
                Rows when is_list(Rows)->
                    R=cowboy_req:stream_reply(200,#{<<"content-type">>=><<"application/x-ndjson">>},Req),
                    [ok=cowboy_req:stream_body([json:encode(Row),10],nofin,R)||Row<-Rows],
                    ok=cowboy_req:stream_body(<<>>,fin,R), R;
                _->cowboy_req:reply(406,Req)
            end;
        _->cowboy_req:reply(Status,#{<<"content-type">>=><<"application/json">>},Payload,Req)
    end,
    {ok,Reply,undefined}.
