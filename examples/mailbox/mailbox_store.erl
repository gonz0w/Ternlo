%% Trusted host. Supply one handle per authorized mailbox and a consistent
%% absolute clock. Never expose the pool or accept a mailbox ID from a payload.
-module(mailbox_store).
-export([open/2, schedule/4, poll/3, ack/4, cancel/2]).

-define(MAX, 9223372036854775807).
-define(ID(N), (is_integer(N) andalso N > 0 andalso N =< ?MAX)).
-define(TIME(N), (is_integer(N) andalso N >= 0 andalso N =< ?MAX)).

open(Pool, Box) when is_pid(Pool), ?ID(Box) ->
    {Pool, Box, plan()}.

plan() ->
    I = <<"bigint">>, T = <<"text">>,
    Row = [I,T,I,T,I,I],
    Fields = "id,payload,due_ms,phase,attempt,ready_ms",
    Queries = [
        {insert, "INSERT INTO mailbox_delivery(mailbox,id,payload,due_ms,ready_ms) "
                 "VALUES($1,$2,$3,$4,$4) ON CONFLICT (mailbox,id) DO NOTHING RETURNING id",
         [I,T,I], [I]},
        {find, "SELECT " ++ Fields ++ " FROM mailbox_delivery "
               "WHERE mailbox=$1 AND id=$2 FOR UPDATE", [I], Row},
        {due, "SELECT " ++ Fields ++ " FROM mailbox_delivery WHERE mailbox=$1 "
              "AND phase IN ('pending','leased') AND ready_ms <= $2 "
              "ORDER BY ready_ms,id LIMIT 1 FOR UPDATE SKIP LOCKED", [I], Row},
        {save, "UPDATE mailbox_delivery SET phase=$3,attempt=$4,ready_ms=$5 "
               "WHERE mailbox=$1 AND id=$2 RETURNING id", [I,T,I,I], [I]}
    ],
    #{<<"queries">> => maps:from_list([
        {K, #{<<"op">> => <<"write">>, <<"sql">> => list_to_binary(Sql),
              <<"params">> => [I|Args], <<"results">> => Types}}
        || {K, Sql, Args, Types} <- Queries])}.

transaction({Pool,Box,Plan}, Fun) ->
    {deadline,Limit}=D=ternlo_rt:deadline(1800),
    Grant=ternlo_db:grant(Pool,Plan,[Box],true,Limit),
    ternlo_db:transaction(Grant, fun(Tx) ->
        Query=fun(Name,Args) -> ternlo_db:query(Tx,Name,Args,D) end,
        Fun(Query)
    end,D).

schedule(Box,Id,Payload,Due) when ?ID(Id), ?TIME(Due), Due < ?MAX, is_binary(Payload),
                                  byte_size(Payload)>0, byte_size(Payload)=<4096 ->
    case binary:match(Payload,<<0>>) =:= nomatch andalso
         unicode:characters_to_binary(Payload) =:= Payload of
        true ->
            transaction(Box,fun(Q) ->
                case Q(insert,[Id,Payload,Due]) of
                    {ok,[Id]} -> {ok,{'Pending',Due}};
                    {ok,[]} ->
                        %% Separate statement sees the winner under READ COMMITTED.
                        case Q(find,[Id]) of
                            {ok,[{Id,Payload,Due,_,_,_}=Row]} -> {ok,receipt(Row)};
                            {ok,[_]} -> {error,conflict};
                            Error -> Error
                        end;
                    Error -> Error
                end
            end);
        false -> {error,invalid}
    end;
schedule(_,_,_,_) -> {error,invalid}.

receipt({_,_,_,Phase,Attempt,Ready}) ->
    {some,Receipt}='warehouse.delivery':receipt(Phase,Attempt,Ready),
    Receipt.

save(Q,Id,Phase,Attempt,Ready,Reply) ->
    case Q(save,[Id,Phase,Attempt,Ready]) of
        {ok,[Id]} -> {ok,Reply};
        Error -> Error
    end.

%% The payload is returned only after the lease transaction commits.
poll(Box,Now,Lease) when ?TIME(Now), ?ID(Lease), Now + Lease =< ?MAX ->
    transaction(Box,fun(Q) ->
        case Q(due,[Now]) of
            {ok,[]} -> {ok,none};
            {ok,[{Id,Payload,_,_,_,_}=Row]} ->
                case 'warehouse.delivery':claim(receipt(Row),Now,Lease) of
                    {some,{'Leased',Attempt,Until}} ->
                        save(Q,Id,<<"leased">>,Attempt,Until,{Id,Payload,Attempt,Until});
                    none -> {error,invalid}
                end;
            Error -> Error
        end
    end);
poll(_,_,_) -> {error,invalid}.

ack(Box,Id,Attempt,Now) when ?ID(Id), ?ID(Attempt), ?TIME(Now) ->
    finish(Box,Id,fun(R) -> 'warehouse.delivery':ack(R,Attempt,Now) end,stale);
ack(_,_,_,_) -> {error,invalid}.

cancel(Box,Id) when ?ID(Id) ->
    finish(Box,Id,fun 'warehouse.delivery':cancel/1,claimed);
cancel(_,_) -> {error,invalid}.

finish(Box,Id,Change,Reason) ->
    transaction(Box,fun(Q) ->
        case Q(find,[Id]) of
            {ok,[]} -> {error,missing};
            {ok,[{_,_,_,_,Attempt,Ready}=Row]} ->
                Current=receipt(Row),
                case Change(Current) of
                    none -> {error,Reason};
                    {some,Current} -> {ok,Current};
                    {some,'Cancelled'} -> save(Q,Id,<<"cancelled">>,0,Ready,'Cancelled');
                    {some,{'Acknowledged',Attempt}=Done} ->
                        save(Q,Id,<<"acknowledged">>,Attempt,Ready,Done)
                end;
            Error -> Error
        end
    end).
