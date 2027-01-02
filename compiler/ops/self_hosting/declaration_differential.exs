defmodule Ternlo.DeclarationDifferential do
  @moduledoc "Compare complete syntax trees and ordered diagnostics."
  alias Ternlo.{
    BootstrapLexer,
    Frontend,
    Layout,
    Lexer,
    Parser,
    Project
  }

  @root Path.join(__DIR__, "frontend")

  def verify!(outcome, sources) do
    origin = %{start: 12, stop: 12, line: 3, column: 4}

    # Compare the client entry point as well as each individual stage below.
    reference = Enum.map(sources, &Ternlo.parse/1)

    BootstrapLexer.with_frontend("ternlo", fn ->
      Enum.zip_with(Enum.with_index(sources, 1), reference, fn {source, index}, expected ->
        compare!("client #{outcome} #{index}", expected, Ternlo.parse(source))
      end)
    end)

    scanned =
      BootstrapLexer.with_lexer("ternlo", fn ->
        true = is_port(BootstrapLexer.active())

        for source <- sources do
          {:ok, physical} = BootstrapLexer.scan(source, origin)
          {physical, Frontend.chunks(physical, &scan_inner/2)}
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
        {Frontend.rows(physical), Frontend.rows(logical), parts}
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

  defdelegate decode(result), to: Ternlo.Frontend

  defp scan_inner(source, origin) do
    result = BootstrapLexer.scan(source, origin)
    ^result = Lexer.scan(source, origin)
    result
  end
end
