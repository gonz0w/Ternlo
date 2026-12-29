%% Trusted adapter. The run schema is chosen locally, never by an HTTP request.
-module(warehouse_store).
-export([start/3,submit/5,status/2,stock/2]).

start(Id,Schema,Tree)->
    match=re:run(Schema,"^wh18_[a-f0-9]{12}$",[{capture,none}]),
    {ok,Pool}=ternlo_db:start_link("/srv/run/.s.PGSQL.55439",2),
    C={Id,Pool,plan(Schema)},
    {ok,[Id]}=query(C,tick,[]),
    spawn_link(fun()->loop(C,Tree) end), C.

plan(S)->
    I= <<"bigint">>, T= <<"text">>, B= <<"boolean">>,
    Specs=[
        {tick,"select @.tick($1)",[],[I]},
        {submit,"select @.submit($1,$2,$3,$4,$5)",[I,I,I,I],[T]},
        {status,"select phase,result,worker from @.commands where key=$2 and $1 between 1 and 3",[I],[T,I,I]},
        {stock,"select available,held,checkpoint,tail,@.owner_for(depot) from @.recovered where depot=$2 and $1 between 1 and 3",[I],[I,I,I,I,I]},
        {claim,"select * from @.claim($1)",[],[I,I,I,I,I,I]},
        {revision,"select set_config('warehouse.revision',$2,true) where $1 between 1 and 3",[T],[T]},
        {finish,"select @.finish($1,$2,$3,$4,$5)",[I,I,B,I],[T]}],
    #{<<"queries">>=>maps:from_list([{K,#{<<"op">>=><<"write">>,
        <<"sql">>=>binary:replace(list_to_binary(Sql),<<"@">>,list_to_binary(S),[global]),
        <<"params">>=>[I|Args],<<"results">>=>Types}}||{K,Sql,Args,Types}<-Specs])}.

tx({Id,Pool,Plan},F)->
    {deadline,Limit}=D=ternlo_rt:deadline(1800),
    Grant=ternlo_db:grant(Pool,Plan,[Id],true,Limit),
    ternlo_db:transaction(Grant,fun(Tx)->F(Tx,D) end,D).

query(C,Key,Args)->tx(C,fun(T,D)->ternlo_db:query(T,Key,Args,D) end).
submit(C,K,A,B,U)->query(C,submit,[K,A,B,U]).
stock(C,D)->query(C,stock,[D]).
status(C,K)->query(C,status,[K]).

loop(C,Tree)->
    Result=case query(C,tick,[]) of
        {ok,_}->tx(C,fun(T,D)->work(Tree,T,D) end);
        Error->Error
    end,
    case Result of
        {ok,[]} -> timer:sleep(350);
        {ok,_} -> ok;
        _ -> io:put_chars("delivery deferred\n"),timer:sleep(500)
    end,
    loop(C,Tree).

work(Tree,T,D)->
    case ternlo_db:query(T,claim,[],D) of
        {ok,[{K,_Depot,V,Stock,Held,Change}]}->
            {ok,{Accept,Balance}}='warehouse.ledger':decide(Tree,{Stock,Held,Change},D),
            Revision=integer_to_binary('warehouse.ledger':revision()),
            {ok,[Revision]}=ternlo_db:query(T,revision,[Revision],D),
            {ok,[Outcome]}=ternlo_db:query(T,finish,[K,V,Accept,Balance],D),
            %% The local harness arms one disposable process only. No public fault endpoint.
            Key=integer_to_binary(K),
            case file:read_file("fault.key") of
                {ok,Key} ->
                    ok=file:write_file("staged",json:encode(#{key=>K,version=>V,balance=>Balance})),
                    erlang:halt(137,[{flush,false}]);
                _->{ok,Outcome}
            end;
        Other -> Other
    end.
