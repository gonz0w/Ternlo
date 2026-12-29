-module(ternlo_parallel).
-export([run/2]).

%% Effects already completed by a sibling cannot be rolled back on cancellation.
run(Jobs,Deadline) ->
    Funs=[fun()->Job(Deadline) end || Job<-Jobs],
    case ternlo_mature:task_all(Funs,Deadline) of
        {ok,Results}->collect(Results,[]);
        Failure->Failure
    end.
collect([],Acc)->{ok,lists:reverse(Acc)};
collect([{ok,V}|Rest],Acc)->collect(Rest,[V|Acc]);
collect([{error,_}=Failure|_],_)->Failure.
