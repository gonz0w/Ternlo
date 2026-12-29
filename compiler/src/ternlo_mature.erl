-module(ternlo_mature).
-export([cluster_classifier/1, ask/5, task_all/2, task_await/2, task_retry/3,
         list_take/2,list_drop/2,list_all/2,list_any/2,list_zip/2,
         assert_property/3,assert_schedules/4]).

cluster_classifier({db,_,_,[1,S],true,_}=Repo)->{ok,{classifier,S,Repo}};
cluster_classifier(_)->{error,'Denied'}.
ask({classifier,S,Repo},S,Q,T,D)->ternlo_mesh:classify(Repo,Q,T,D);
ask(_,_,_,_,_)->{error,'Denied'}.

remaining(D)->max(0,D-erlang:monotonic_time(millisecond)).
task_await(Job,D)->case task_all([Job],D) of {ok,[V]}->{ok,V}; E->E end.

%% A separate link domain prevents worker exits from taking down the caller.
%% Use the monitor result as the sole reply, including on cancellation.
task_all(Jobs,{deadline,D}) when length(Jobs)=<16 ->
    case remaining(D) of
        0 -> {error,'TimedOut'};
        _ -> join(Jobs,D)
    end;
task_all(_,_)->{error,'Overloaded'}.

join(Jobs,D) ->
    Parent=self(),
    {Pid,M}=spawn_monitor(fun()->
        P=monitor(process,Parent), Owner=self(),
        Children=[spawn_link(fun()->Owner!{self(),F()} end)||F<-Jobs],
        Values=[receive
                    {C,V}->V;
                    {'DOWN',P,process,Parent,_}->exit(cancelled)
                end || C<-Children],
        exit({finished,Values})
    end),
    receive
        {'DOWN',M,process,Pid,{finished,Vs}}->
            case remaining(D) of 0->{error,'TimedOut'}; _->{ok,Vs} end;
        {'DOWN',M,process,Pid,_}->{error,'Unavailable'}
    after remaining(D)->
        exit(Pid,kill), receive {'DOWN',M,process,Pid,_}->ok end,
        {error,'TimedOut'}
    end.

task_retry(N,{deadline,D}=Limit,F) when N>=1,N=<4 -> retry(N,D,Limit,F,5);
task_retry(_,_,_)->{error,'InvalidRequest'}.
retry(N,D,Limit,F,Delay)->
    case remaining(D) of
        0->{error,'TimedOut'};
        _->case F(Limit) of
            {error,R} when N>1, (R=:='Unavailable' orelse R=:='Overloaded') ->
                timer:sleep(min(remaining(D),Delay+rand:uniform(Delay))),
                retry(N-1,D,Limit,F,Delay*2);
            Result->Result
        end
    end.

list_take(X,N)->lists:sublist(X,max(0,N)).
list_drop(X,N)->lists:nthtail(min(length(X),max(0,N)),X).
list_all(X,F)->lists:all(F,X).
list_any(X,F)->lists:any(F,X).
list_zip(X,Y)->lists:zip(X,Y,trim).

assert_property(Seed,N,F) when N>=1,N=<10000 ->
    lists:foldl(fun(I,S)->
        {K,S1}=rand:uniform_s(65536,S), X=K-32769,
        case F(X) of true->S1; false->error({property,Seed,I,X}) end
    end,rand:seed_s(exsss,Seed),lists:seq(1,N)),unit;
assert_property(_,_,_)->error(property_count).
assert_schedules(Items,Init,Step,Test) when length(Items)=<6 ->
    schedules(Items,Init,Step,Test,[]),unit;
assert_schedules(_,_,_,_)->error(schedule_limit).
schedules([],State,_,Test,Trace)->
    case Test(State) of true->ok; false->error({schedule,lists:reverse(Trace)}) end;
schedules(Items,State,Step,Test,Trace)->
    lists:foreach(fun({I,Item})->
        schedules(lists:delete(Item,Items),Step(State,Item),Step,Test,[I|Trace])
    end,lists:enumerate(Items)).
