#!/usr/bin/env escript
%%! -noshell -noinput +S 2:2
%% A single private pipe, started in the trusted compiler directory.
-mode(compile).
main([]) ->
    Port = open_port({fd, 0, 1}, [binary, {packet, 4}, eof]),
    Scanner = ['lexer.literals', 'lexer.scanner', 'lexer.spans', 'lexer.utf8', 'lexer.words'],
    receive
        {Port, {data, Data}} when byte_size(Data) =< 16777216 ->
            Beams = binary_to_term(Data, [safe]),
            Names = case length(Beams) of
                5 -> Scanner;
                7 -> Scanner ++ ['frontend.layout', 'frontend.declarations']
            end,
            lists:foreach(fun({Name, Beam}) ->
                non_existing = code:which(Name),
                {module, Name} = code:load_binary(Name, "bootstrap", Beam)
            end, lists:zip(Names, Beams)),
            true = port_command(Port, <<"ready">>),
            serve(Port, length(Beams) =:= 7);
        {Port, eof} -> halt(1)
    after 10000 -> halt(1)
    end.

serve(Port, Frontend) ->
    receive
        {Port, eof} -> halt(1);
        {Port, {data, <<"quit">>}} -> halt(0);
        {Port, {data, Data}} when byte_size(Data) =< 2097152;
                                  Frontend, byte_size(Data) =< 16777216 ->
            Result = request(binary_to_term(Data, [safe]), Frontend),
            Reply = term_to_binary(Result),
            true = byte_size(Reply) =< 16777216,
            true = port_command(Port, Reply),
            serve(Port, Frontend)
    end.

request({Source,A,B,L,C}, _) when is_binary(Source), byte_size(Source) =< 1048577 ->
    'lexer.scanner':scan(Source, {'Location',A,B,L,C});
request({layout, Rows}, true) ->
    'frontend.layout':logical(tokens(Rows));
request({parse, Rows, Chunks}, true) ->
    Parts = maps:map(fun(_, Xs) -> lists:map(fun part/1, Xs) end, Chunks),
    'frontend.declarations':parse('frontend.layout':logical(tokens(Rows)), Parts).

tokens(Rows) -> [{'Token',K,T,A,B,L,C} || {K,T,A,B,L,C} <- Rows].

part({0, Text}) -> {'Plain',Text};
part({1, Rows}) -> {'Embedded',tokens(Rows)};
part({2,K,M,A,B,L,C}) -> {'Broken',{'Problem',K,M,A,B,L,C}}.
