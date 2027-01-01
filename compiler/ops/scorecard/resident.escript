#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Source, Out]) ->
    2 = erlang:system_info(schedulers_online),
    io:put_chars("ready\n"),
    loop(Source, Out, 6).

loop(Source, Out, Left) ->
    case io:get_line("") of
        "build\n" when Left > 0 ->
            {ok, Mod, Beam, []} = compile:noenv_file(Source,
                [binary, deterministic, warnings_as_errors, return_errors, return_warnings]),
            ok = file:write_file(filename:join(Out, atom_to_list(Mod) ++ ".beam"), Beam),
            io:put_chars("ok\n"),
            loop(Source, Out, Left - 1);
        "quit\n" -> ok;
        _ -> halt(1)
    end.
