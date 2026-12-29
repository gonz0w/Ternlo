%% A read grant names exactly one operator-selected regular file. Borrowers
%% never receive the descriptor. The owner maintains a LIFO stack per process.
-module(ternlo_resource).
-behaviour(gen_server).
-include_lib("kernel/include/file.hrl").
-export([open/1, stop/1, stats/1, using/2, read_all/2]).
-export([init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2]).

open(undefined) -> denied;
open(Path) ->
    Key = make_ref(),
    {ok,P} = gen_server:start_link(?MODULE,{Path,Key},[]),
    {input,P,Key}.

stop(denied) -> ok;
stop({input,P,_}) ->
    try gen_server:stop(P,normal,1000)
    catch exit:_ -> exit(P,kill) end.

stats({input,P,K}) -> gen_server:call(P,{stats,K}).
using({input,P,K},Body) ->
    case request(P,{acquire,K}) of
        {ok,Id} ->
            Lease = {lease,P,Id},
            try Body(Lease) of
                Value ->
                    case request(P,{release,Id}) of
                        ok -> Value;
                        {error,E} -> throw({ternlo_return,E})
                    end
            catch Class:Reason:Stack ->
                _ = request(P,{release,Id}),
                erlang:raise(Class,Reason,Stack)
            end;
        {error,E} -> throw({ternlo_return,E})
    end;
using(denied,_) -> throw({ternlo_return,'Denied'}).

read_all({lease,P,Id},Limit) -> request(P,{read,Id,Limit}).
request(P,Msg) ->
    try gen_server:call(P,Msg,1000)
    catch exit:{timeout,_} ->
        %% A stuck descriptor owner cannot be reused after uncertain cleanup.
        exit(P,kill), {error,'TimedOut'};
        exit:_ -> {error,'Unavailable'}
    end.

init({Path,K}) ->
    {ok,#{path=>Path,key=>K,stack=>[],opened=>0,closed=>0,failures=>0}}.

handle_call({stats,K},_,#{key:=K,stack:=L}=S) ->
    {reply,(maps:with([opened,closed,failures],S))#{active=>length(L)},S};
handle_call({acquire,K},{Pid,_},#{key:=K,path:=Path,stack:=L,opened:=N}=S) when length(L)<32 ->
    case open_regular(Path) of
        {ok,F} ->
            Id=make_ref(),
            Ref=monitor(process,Pid),
            {reply,{ok,Id},S#{stack:=[{Id,Pid,Ref,F}|L],opened:=N+1}};
        _ -> {reply,{error,'Unavailable'},S}
    end;
handle_call({acquire,K},_,#{key:=K}=S) -> {reply,{error,'Overloaded'},S};
handle_call({read,Id,Limit},{Pid,_},#{stack:=L}=S) ->
    Reply = case lists:keyfind(Id,1,L) of
        {Id,Pid,_,F} when is_integer(Limit),Limit>=0,Limit=<1048576 ->
            case file:pread(F,0,Limit+1) of
                eof -> {ok,<<>>};
                {ok,B} when byte_size(B)=<Limit -> {ok,B};
                {ok,_} -> {error,'Overloaded'};
                _ -> {error,'Unavailable'}
            end;
        _ -> {error,'Denied'}
    end,
    {reply,Reply,S};
handle_call({release,Id},{Pid,_},#{stack:=L}=S) ->
    case lists:keyfind(Pid,2,L) of
        {Id,Pid,_,_}=Entry ->
            {Status,Next}=release(Entry,S#{stack:=lists:delete(Entry,L)}),
            {reply,Status,Next};
        _ -> {reply,{error,'Denied'},S}
    end;
handle_call(_,_,S) -> {reply,{error,'Denied'},S}.

open_regular(Path) ->
    case file:read_link_info(Path) of
        {ok,#file_info{type=regular,inode=I,major_device=D}} ->
            case file:open(Path,[raw,read,binary]) of
                {ok,F} ->
                    case file:read_file_info(F) of
                        {ok,#file_info{type=regular,inode=I,major_device=D}} -> {ok,F};
                        _ -> file:close(F),error
                    end;
                E -> E
            end;
        _ -> error
    end.

release({_,_,Ref,F},#{closed:=N,failures:=Failed}=S) ->
    demonitor(Ref,[flush]),
    try file:close(F) of
        ok -> {ok,S#{closed:=N+1}};
        _ -> {{error,'Unavailable'},S#{failures:=Failed+1}}
    catch _:_ -> {{error,'Unavailable'},S#{failures:=Failed+1}} end.

handle_info({'DOWN',_,process,Pid,_},#{stack:=L}=S) ->
    {Dead,Live}=lists:partition(fun({_,P,_,_})->P=:=Pid end,L),
    {noreply,cleanup(Dead,S#{stack:=Live})};
handle_info(_,S) -> {noreply,S}.
handle_cast(_,S) -> {noreply,S}.
cleanup(L,S) -> lists:foldl(fun(E,A)->element(2,release(E,A)) end,S,L).
terminate(_,#{stack:=L}=S) -> cleanup(L,S),ok.
