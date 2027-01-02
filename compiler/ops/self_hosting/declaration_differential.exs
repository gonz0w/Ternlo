defmodule Ternlo.DeclarationDifferential do
  @moduledoc "Compare complete syntax trees and ordered diagnostics."
  alias Ternlo.{
    BootstrapLexer,
    Diagnostic,
    Layout,
    Lexer,
    Node,
    Parser,
    Project,
    TextLiteral,
    Token
  }

  @root Path.join(__DIR__, "frontend")

  def verify!(outcome, sources) do
    origin = %{start: 12, stop: 12, line: 3, column: 4}

    scanned =
      BootstrapLexer.with_lexer("ternlo", fn ->
        true = is_port(BootstrapLexer.active())

        for source <- sources do
          {:ok, physical} = BootstrapLexer.scan(source, origin)
          {physical, chunks(physical, %{})}
        end
      end)

    streams =
      Enum.zip_with(sources, scanned, fn source, {physical, parts} ->
        {:ok, ^physical} = Lexer.scan(source, origin)
        logical = Layout.logical(physical)

        expected =
          case Parser.parse(logical) do
            {:ok, tree} when outcome == :ok ->
              {:ok, tree}

            {:error, errors} when outcome == :error ->
              {:error, errors}

            other ->
              raise "unexpected reference for #{inspect(String.slice(source, 0, 80))}: #{inspect(other, limit: 15)}"
          end

        {physical, logical, parts, expected}
      end)

    files =
      Path.wildcard(Path.join(@root, "*.ternlo")) |> Map.new(&{Path.basename(&1), File.read!(&1)})

    {:ok, entries} = Project.check(files)
    {:ok, modules} = Project.compile(entries)

    inputs =
      for {physical, logical, parts, _} <- streams do
        {rows(physical), rows(logical), parts}
      end

    {out, status} =
      Ternlo.VM.execute(modules, inputs, """
      Tokens = fun(Rows) -> [{'Token',K,T,A,B,L,C} || {K,T,A,B,L,C} <- Rows] end,
      Part = fun
        ({0,Text}) -> {'Plain',Text};
        ({1,Rows}) -> {'Embedded',Tokens(Rows)};
        ({2,K,M,A,B,L,C}) -> {'Broken',{'Problem',K,M,A,B,L,C}}
      end,
      Run = fun({Physical, Logical, Chunks}) ->
        Parts = maps:map(fun(_, Xs) -> lists:map(Part, Xs) end, Chunks),
        Direct = Tokens(Logical),
        Direct = 'frontend.layout':logical(Tokens(Physical)),
        'frontend.declarations':parse(Direct, Parts)
      end,
      io:put_chars(base64:encode(term_to_binary(lists:map(Run, Input)))),
      halt().
      """)

    if status != 0, do: raise(String.slice(out, -700, 700))
    actual = out |> Base.decode64!() |> :erlang.binary_to_term([:safe])
    true = length(actual) == length(streams)

    Enum.zip_with(Enum.with_index(streams, 1), actual, fn {{_, _, _, expected}, index}, result ->
      compare!("{#{outcome}, #{index}}", expected, decode(result))
    end)
  end

  def compare!(id, expected, candidate) do
    if expected !== candidate do
      raise "declaration mismatch in #{id} at " <> difference(expected, candidate, "root")
    end
  end

  # Only descend on failure. Large trees often share many identical declarations.
  defp difference({tag, a}, {tag, b}, path), do: difference(a, b, path <> ".#{tag}")

  defp difference(a, b, path) when is_map(a) and is_map(b) do
    keys = Enum.sort(Enum.uniq(Map.keys(a) ++ Map.keys(b)))
    key = Enum.find(keys, &(Map.fetch(a, &1) !== Map.fetch(b, &1)))
    difference(Map.get(a, key, :absent), Map.get(b, key, :absent), path <> ".#{key}")
  end

  defp difference(a, b, path) when is_list(a) and is_list(b), do: differing_item(a, b, path, 0)
  defp difference(a, b, path), do: "#{path}: #{inspect(a, limit: 6)} vs #{inspect(b, limit: 6)}"

  defp differing_item([x | xs], [x | ys], path, i), do: differing_item(xs, ys, path, i + 1)
  defp differing_item([a | _], [b | _], path, i), do: difference(a, b, "#{path}[#{i}]")
  defp differing_item(_, _, path, i), do: "#{path}[#{i}]: different list lengths"

  # Share only the lexical split and unescaping. Never feed an Elixir expression
  # tree to the candidate. Preserve the original byte and scalar origins.
  defp chunks(tokens, acc) do
    Enum.reduce(tokens, acc, fn
      %Token{kind: kind} = token, known when kind in [:multi, :interpolated] ->
        {_, parts} = TextLiteral.read(token.text, token)

        {entries, nested} =
          Enum.map_reduce(parts, known, fn
            {:text, text}, seen ->
              {{0, TextLiteral.decode(text)}, seen}

            {:expr, index, source}, seen ->
              origin = Lexer.position(token, binary_part(token.text, 0, index))
              result = BootstrapLexer.scan(source, origin)
              ^result = Lexer.scan(source, origin)

              case result do
                {:ok, inner} -> {{1, rows(inner)}, chunks(inner, seen)}
                {:error, [e]} -> {{2, e.code, e.message, e.start, e.stop, e.line, e.column}, seen}
              end
          end)

        Map.put(nested, token.start, entries)

      _, known ->
        known
    end)
  end

  defp rows(tokens) do
    for t <- tokens, do: {Atom.to_string(t.kind), t.text, t.start, t.stop, t.line, t.column}
  end

  def decode({:Parsed, tree}), do: {:ok, unpack(tree)}
  def decode({:Invalid, errors}), do: {:error, Enum.map(errors, &diagnostic/1)}

  defp diagnostic({:Problem, code, message, a, b, line, column}) do
    %Diagnostic{code: code, message: message, start: a, stop: b, line: line, column: column}
  end

  defp unpack({:Branch, kind, a, b, pairs}) do
    fields = Map.new(pairs, fn {key, v} -> {String.to_existing_atom(key), unpack(v)} end)
    if map_size(fields) != length(pairs), do: raise(ArgumentError, "duplicate syntax field")
    %Node{kind: String.to_existing_atom(kind), start: a, stop: b, fields: fields}
  end

  defp unpack({:Leaf, {:Token, kind, text, a, b, line, column}}) do
    %Token{
      kind: String.to_existing_atom(kind),
      text: text,
      start: a,
      stop: b,
      line: line,
      column: column
    }
  end

  defp unpack({:Series, xs}), do: Enum.map(xs, &unpack/1)
  defp unpack(:Missing), do: nil
  defp unpack({:Flag, x}) when is_boolean(x), do: x
  defp unpack({:Number, x}) when is_integer(x), do: x
  defp unpack({:Label, x}) when is_binary(x), do: x
end
