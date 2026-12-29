-module(ternlo_debug).
-export([point/6]).
point(Path,Name,Line,Args,Ref,Entry)->
    case Entry orelse get(stepping)=:=Ref of
        true-> case stop(Path,Name,Line,Args) of
            next->put(stepping,Ref);
            go->erase(stepping)
        end;
        false->ok
    end.

stop(Path,Name,Line,Args) ->
    Values=[#{name=>K,value=>iolist_to_binary(io_lib:format("~p",[V])),variablesReference=>0}
            ||{K,V}<-Args, is_number(V) orelse is_boolean(V)],
    io:put_chars([json:encode(#{path=>Path,name=>Name,line=>Line,values=>Values}),10]),
    case io:get_line("") of "go\n"->go; "next\n"->next; _->halt(1) end.
