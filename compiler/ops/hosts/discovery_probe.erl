%% Bounded correctness probe for the three private hosts. No distributed Erlang.
-module(discovery_probe).
-export([local/0, run/1]).
-define(D, ternlo_discovery).
-define(PORT, 19929).
-define(NAME, <<"stock">>).

projection() ->
    M = 'warehouse.stock',
    Rows = [{1,{'Reserve',8}}, {2,{'Refund',3}}, {3,{'Release',5}}, {4,{'Credit',2}}],
    S = {97,0},
    Cold = {{some,S},[{0,<<"initial">>}|[{N,<<"applied">>} || N <- lists:seq(1,4)]]},
    Cold = M:stock_recover_trace(none, Rows, 4),
    Cold = M:stock_recover_trace(none, Rows, 4),
    Base = {some,{3,{95,0}}},
    Tail = lists:nthtail(3, Rows),
    {{some,S},[{3,<<"snapshot">>},{4,<<"applied">>}]} = M:stock_recover_trace(Base,Tail,4),
    {ok, {Pid,_}=Handle} = M:'$Stock$start_link'(Base,Tail,4),
    {4,S} = ternlo_persistent:state(Handle),
    {Pid, Handle}.

%% Only a position travels in a successful read. No peer chooses code or a PID.
encode({lookup, ?NAME, Gen}) -> <<1,Gen:32>>;
encode({call, ?NAME, Gen, Token, head}) -> <<2,Gen:32,Token:16/binary>>.
decode(<<1,G:32>>) -> {lookup, ?NAME, G};
decode(<<2,G:32,T:16/binary>>) -> {call, ?NAME, G, T, head}.

reply({ok,Token}) when is_binary(Token) -> <<1,Token:16/binary>>;
reply({ok,Head}) -> <<2,Head:64>>;
reply({error,missing}) -> <<3>>;
reply({error,stale}) -> <<4>>.
result(<<1,T:16/binary>>) -> {ok,T};
result(<<2,N:64>>) -> {ok,N};
result(<<3>>) -> {error,missing};
result(<<4>>) -> {error,stale}.

client(X) ->
    {Pid,H} = projection(),
    true = is_process_alive(Pid),
    R = #{?NAME=>{2,1}},
    {error,missing} = ?D:lookup(R,?NAME,X),
    {ok,A} = ?D:lookup(R,?NAME,X),
    {error,unavailable} = ?D:call(R,A,head,X),
    {error,stale} = ?D:call(R,A,head,X),
    {ok,B} = ?D:lookup(R,?NAME,X),
    {error,stale} = ?D:call(R,B,head,X),
    {ok,C} = ?D:lookup(R,?NAME,X),
    {ok,4} = ?D:call(R,C,head,X),
    {error,stale} = ?D:lookup(#{?NAME=>{3,1}},?NAME,X),
    New = #{?NAME=>{3,2}},
    {ok,D} = ?D:lookup(New,?NAME,X),
    {ok,4} = ?D:call(New,D,head,X),
    ternlo_persistent:stop(H).

server(Id, Exchange) ->
    {Pid,H} = projection(),
    Gen = Id-1,
    Export = #{?NAME=>?D:bind(Gen,Pid)},
    Serve = fun(Exports,Handle) ->
        Exchange(fun(Packet) ->
            Read = fun(Target,head) ->
                {Target,_} = Handle,
                {N,_} = ternlo_persistent:state(Handle),
                {ok,N}
            end,
            reply(?D:serve(Exports,decode(Packet),Read))
        end)
    end,
    case Id of
        2 ->
            Serve(#{},H),
            Serve(Export,H),
            Exchange(fun(_) -> drop end),
            Serve(Export,H),
            ok = ternlo_persistent:stop(H),
            {New,Next} = projection(),
            Rebound = #{?NAME=>?D:bind(Gen,New)},
            [Serve(Rebound,Next) || _ <- lists:seq(1,3)],
            ternlo_persistent:stop(Next);
        3 ->
            [Serve(Export,H) || _ <- lists:seq(1,3)],
            ternlo_persistent:stop(H)
    end.

local() ->
    Serve = fun(F) ->
        receive {From,B} -> From ! {self(),F(B)} after 5000 -> error(timeout) end
    end,
    Servers = maps:from_list([{I,spawn_link(fun() -> server(I,Serve) end)} || I <- [2,3]]),
    client(fun(Id,Request) ->
        P = maps:get(Id,Servers),
        P ! {self(),encode(Request)},
        receive {P,Data} -> result(Data) after 5000 -> error(timeout) end
    end).

run(Id) ->
    logger:set_primary_config(level, emergency),
    {ok,_} = application:ensure_all_started(ssl),
    {ok,B} = file:read_file("/srv/run/mesh.json"),
    #{<<"pins">>:=Pins} = json:decode(B),
    Key = "/srv/run/peer" ++ integer_to_list(19553+Id),
    TLS = [binary,{active,false},{packet,4},{packet_size,64},{versions,['tlsv1.3']},
           {verify,verify_peer},{log_level,none},{send_timeout,2000},
           {certfile,Key++".pem"},{keyfile,Key++".key"},{cacertfile,"/srv/run/mesh-ca.pem"}],
    case Id of
        1 -> client(fun(Peer,Request) ->
            {ok,S} = ssl:connect({10,14,0,Peer},?PORT,[{server_name_indication,"localhost"}|TLS],3000),
            try
                verify(S,Peer,Pins),
                ok = ssl:send(S,encode(Request)),
                {ok,Data} = ssl:recv(S,0,3000),
                result(Data)
            after ssl:close(S,100) end
        end);
        _ ->
            {ok,L} = ssl:listen(?PORT,[{ip,{10,14,0,Id}},{fail_if_no_peer_cert,true}|TLS]),
            ok = file:write_file("ready",<<>>),
            try server(Id,fun(F) ->
                {ok,T} = ssl:transport_accept(L,10000),
                {ok,S} = ssl:handshake(T,3000),
                try
                    verify(S,1,Pins),
                    {ok,Packet} = ssl:recv(S,0,3000),
                    case F(Packet) of
                        drop -> ok;
                        Reply -> ok = ssl:send(S,Reply)
                    end
                after ssl:close(S,100) end
            end)
            after ssl:close(L) end
    end.

verify(S,Peer,Pins) ->
    {ok,Der} = ssl:peercert(S),
    Pin = maps:get(integer_to_binary(Peer),Pins),
    Pin = binary:encode_hex(crypto:hash(sha256,Der),lowercase),
    ok.
