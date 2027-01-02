#!/usr/bin/env escript
%%! -noshell -noinput +S 2:2
%% A single private pipe, started in the trusted compiler directory.
-mode(compile).
main([]) ->
    Port = open_port({fd, 0, 1}, [binary, {packet, 4}, eof]),
    Names = ['lexer.literals', 'lexer.scanner', 'lexer.spans', 'lexer.utf8', 'lexer.words'],
    receive
        {Port, {data, Data}} when byte_size(Data) =< 16777216 ->
            Beams = binary_to_term(Data, [safe]),
            5 = length(Beams),
            lists:foreach(fun({Name, Beam}) ->
                non_existing = code:which(Name),
                {module, Name} = code:load_binary(Name, "bootstrap", Beam)
            end, lists:zip(Names, Beams)),
            true = port_command(Port, <<"ready">>),
            serve(Port);
        {Port, eof} -> halt(1)
    after 10000 -> halt(1)
    end.

serve(Port) ->
    receive
        {Port, eof} -> halt(1);
        {Port, {data, <<"quit">>}} -> halt(0);
        {Port, {data, Data}} when byte_size(Data) =< 2097152 ->
            {Source,A,B,L,C} = binary_to_term(Data, [safe]),
            Result = 'lexer.scanner':scan(Source, {'Location',A,B,L,C}),
            Reply = term_to_binary(Result),
            true = byte_size(Reply) =< 16777216,
            true = port_command(Port, Reply),
            serve(Port)
    end.
