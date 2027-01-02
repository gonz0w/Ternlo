defmodule Ternlo.DeclarationDifferential do
  @moduledoc "Compare declaration structure without descending into expressions."
  alias Ternlo.{BootstrapLexer, Diagnostic, Layout, Lexer, Node, Parser, Project, Token}
  @root Path.join(__DIR__, "frontend")

  def verify!(outcome, sources) do
    origin = %{start: 12, stop: 12, line: 3, column: 4}

    scanned =
      BootstrapLexer.with_lexer("ternlo", fn ->
        true = is_port(BootstrapLexer.active())
        Enum.map(sources, &BootstrapLexer.scan(&1, origin))
      end)

    streams =
      Enum.zip_with(sources, scanned, fn source, {:ok, physical} ->
        {:ok, ^physical} = Lexer.scan(source, origin)
        logical = Layout.logical(physical)

        expected =
          case Parser.parse(logical) do
            {:ok, tree} when outcome == :ok ->
              {:ok, project(tree)}

            {:error, errors} when outcome == :error ->
              {:error, errors}

            other ->
              raise "unexpected reference for #{inspect(String.slice(source, 0, 80))}: #{inspect(other, limit: 15)}"
          end

        {physical, logical, expected}
      end)

    files =
      Path.wildcard(Path.join(@root, "*.ternlo")) |> Map.new(&{Path.basename(&1), File.read!(&1)})

    {:ok, entries} = Project.check(files)
    {:ok, modules} = Project.compile(entries)

    inputs =
      for {physical, logical, _} <- streams do
        {rows(physical), rows(logical)}
      end

    {out, status} =
      Ternlo.VM.execute(modules, inputs, """
      Tokens = fun(Rows) -> [{'Token',K,T,A,B,L,C} || {K,T,A,B,L,C} <- Rows] end,
      Run = fun({Physical, Logical}) ->
        Direct = Tokens(Logical),
        Direct = 'frontend.layout':logical(Tokens(Physical)),
        'frontend.declarations':parse(Direct)
      end,
      io:put_chars(base64:encode(term_to_binary(lists:map(Run, Input)))),
      halt().
      """)

    if status != 0, do: raise(String.slice(out, -700, 700))
    actual = out |> Base.decode64!() |> :erlang.binary_to_term([:safe])
    true = length(actual) == length(streams)

    Enum.zip_with(Enum.with_index(streams, 1), actual, fn {{_, _, expected}, index}, result ->
      compare!("{#{outcome}, #{index}}", expected, decode(result))
    end)
  end

  def compare!(id, expected, candidate) do
    if expected !== candidate do
      raise "declaration mismatch in #{id}: #{inspect(expected, limit: 80)} vs #{inspect(candidate, limit: 80)}"
    end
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
  defp unpack({:Hole, a, b}), do: {:deferred, a, b}

  def project(%Node{kind: k, fields: fields} = node) do
    mapped =
      Map.new(fields, fn {key, value} ->
        # The synthetic async wrapper begins before the function name.
        child =
          if k == :function and key == :body and value != nil and value.start < fields.name.start do
            project(value)
          else
            field(k, key, value)
          end

        {key, child}
      end)

    %{node | fields: mapped}
  end

  def project(xs) when is_list(xs), do: Enum.map(xs, &project/1)
  def project(x), do: x

  defp field(:attribute, :args, args), do: Enum.map(args, &hole/1)

  defp field(k, :body, %Node{} = b) when k in [:function, :handler, :persistent, :lambda] do
    hole(b)
  end

  defp field(k, key, %Node{} = x)
       when {k, key} in [
              {:parameter, :default},
              {:constant, :value},
              {:actor, :initial},
              {:persistent, :initial},
              {:child, :init}
            ],
       do: hole(x)

  defp field(_, _, x), do: project(x)
  defp hole(x), do: {:deferred, x.start, x.stop}
end
