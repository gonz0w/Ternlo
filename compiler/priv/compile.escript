#!/usr/bin/env escript
%%! -noshell -noinput +S 2:2
%% This VM is discarded after one compilation. Only the compiler supplies
%% the abstract forms. No Ternlo source or generated module is evaluated.
-mode(compile).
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

symbols({ternlo_symbol, Binary}) when is_binary(Binary), byte_size(Binary) =< 255 ->
    binary_to_atom(Binary, utf8);
symbols(Tuple) when is_tuple(Tuple) ->
    list_to_tuple([symbols(X) || X <- tuple_to_list(Tuple)]);
symbols(List) when is_list(List) -> [symbols(X) || X <- List];
symbols(X) -> X.
