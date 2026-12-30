%% Trusted adapter. The run schema is chosen locally, never by an HTTP request.
-module(warehouse_store).
-export([start/3,open/3,once/2,recover/2,submit/5,status/2,stock/2]).

start(Id,Schema,Tree)->
    C=open(Id,Schema,"/srv/run/.s.PGSQL.55439"),
    {ok,[Id]}=query(C,tick,[]),
    spawn_link(fun()->loop(C,Tree) end), C.

open(Id,Schema,Socket) when Id>=1, Id=<3 ->
    match=re:run(Schema,"^wh18_[a-f0-9]{12}$",[{capture,none}]),
    {ok,Pool}=ternlo_db:start_link(Socket,2),
    {Id,Pool,plan(Schema)}.

plan(S)->
    I= <<"bigint">>, T= <<"text">>, B= <<"boolean">>,
    Specs=[
        {tick,"select @.tick($1)",[],[I]},
        {submit,"select @.submit($1,$2,$3,$4,$5)",[I,I,I,I],[T]},
        {status,"select phase,result,worker from @.commands where key=$2 and $1 between 1 and 3",[I],[T,I,I]},
        {stock,"select available,held,checkpoint,tail,@.owner_for(depot) from @.recovered where depot=$2 and $1 between 1 and 3",[I],[I,I,I,I,I]},
        {claim,"select * from @.claim($1)",[],[I,I,I,I,I,I]},
        {command,"select phase,src,dst,units from @.commands where key=$2 and $1 between 1 and 3",
         [I],[T,I,I,I]},
        {base,"select s.version,b.seq,b.available,b.held from @.streams s "
              "join @.snapshots b on b.depot=s.id where s.id=$2 and $1 between 1 and 3 "
              "for share of s", [I],[I,I,I,I]},
        %% The optional format column appeared in migration 002. Preserve
        %% writer revision while projecting either schema into the v1 codec.
        {tail,"select json_build_array('warehouse.stock',1,json_build_array("
              "depot,seq,key,worker,coalesce((to_jsonb(e)->>'format')::int,1),"
              "phase,delta,hold_delta))::text from @.events e "
              "where depot=$2 and seq>$3 and $1 between 1 and 3 order by seq limit 3",
         [I,I],[T]},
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

once(C,Tree)->
    case query(C,tick,[]) of
        {ok,_}->tx(C,fun(T,D)->work(Tree,T,D) end);
        Error->Error
    end.

loop(C,Tree)->
    case once(C,Tree) of
        {ok,[]} -> timer:sleep(350);
        {ok,_} -> ok;
        _ -> io:put_chars("delivery deferred\n"),timer:sleep(500)
    end,
    loop(C,Tree).

recover(C,Depot) ->
    tx(C,fun(T,D) -> {ok,projection(T,D,Depot)} end).

projection(T,D,Depot) ->
    {ok,[{Head,N,A,H}]}=ternlo_db:query(T,base,[Depot],D),
    true=Head>=N andalso Head-N<3,
    {ok,Wires}=ternlo_db:query(T,tail,[Depot,N],D),
    {some,{Stock,Held}}='warehouse.workflow':restore(Depot,N,A,H,Wires,Head),
    {Head,Stock,Held}.

work(Tree,T,D)->
    case ternlo_db:query(T,claim,[],D) of
        {ok,[{K,Depot,V,Stock,Held,Change}]}->
            {ok,[{Phase,Src,Dst,Units}]}=ternlo_db:query(T,command,[K],D),
            {V,Stock,Reserved}=projection(T,D,Depot),
            case Phase of
                <<"credit">> ->
                    Depot=Dst,
                    {_,_,Escrow}=projection(T,D,Src),
                    true=Escrow>=Units,
                    Held=Reserved;
                <<"refund">> -> Depot=Src, Held=Reserved-Units;
                <<"debit">> -> Depot=Src, Held=Reserved
            end,
            {some,{Accept,Balance,Outcome}}='warehouse.workflow':plan(Phase,Dst,Units,Stock,Reserved),
            %% The supervised inventory actor and SQL guard must agree with
            %% native replay and the proposed phase before the transaction commits.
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
