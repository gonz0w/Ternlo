#!/usr/bin/env escript
%%! -noshell -noinput +S 2:2
%% Only the trusted compiler supplies the abstract forms. No Ternlo source or generated module is evaluated.
-mode(compile).
main(["session"]) ->
    Port = open_port({fd, 0, 1}, [binary, {packet, 4}, eof]),
    true = port_command(Port, <<"ready">>),
    serve(Port, 0);
main([Input, Output]) ->
    {ok, Data} = file:read_file(Input),
    Forms = symbols(binary_to_term(Data)),
    case compile:noenv_forms(Forms, [binary, deterministic, return_errors, return_warnings]) of
        {ok, _, Beam, _Warnings} -> ok = file:write_file(Output, Beam);
        {error, Errors, _Warnings} ->
            lists:foreach(fun({_, Messages}) ->
                lists:foreach(fun({Loc, Mod, Reason}) ->
                    io:format("~p ~ts~n", [Loc, Mod:format_error(Reason)])
                end, Messages)
            end, Errors),
            halt(1)
    end.

%% One private port. A separate job process discards compiler state per module.
serve(Port, Count) ->
    receive
        {Port, eof} -> halt(0);
        {Port, {data, <<"quit">>}} -> halt(0);
        {Port, {data, Data}} when Count < 100, byte_size(Data) =< 16777216 ->
            Parent = self(),
            {Pid, Ref} = spawn_monitor(fun() ->
                Forms = symbols(binary_to_term(Data)),
                {ok, _, Beam, _} = compile:noenv_forms(Forms,
                    [binary, deterministic, return_errors, return_warnings]),
                Parent ! {self(), Beam}
            end),
            receive
                {Pid, Beam} when byte_size(Beam) =< 16777216 ->
                    demonitor(Ref, [flush]),
                    case erlang:system_info(atom_count) < 65536 of true -> ok; false -> halt(1) end,
                    true = port_command(Port, Beam),
                    serve(Port, Count + 1);
                {Port, eof} -> halt(1);
                {'DOWN', Ref, process, Pid, _} -> halt(1)
            after 25000 -> halt(1)
            end;
        _ -> halt(1)
    end.

symbols({ternlo_symbol, Binary}) when is_binary(Binary), byte_size(Binary) =< 255 ->
    binary_to_atom(Binary, utf8);
symbols(Tuple) when is_tuple(Tuple) ->
    list_to_tuple([symbols(X) || X <- tuple_to_list(Tuple)]);
symbols(List) when is_list(List) -> [symbols(X) || X <- List];
symbols(X) -> X.
