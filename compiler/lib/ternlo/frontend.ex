defmodule Ternlo.FrontendError do
  defexception message:
                 "B1004 Ternlo frontend unavailable or failed. Retry explicitly with --frontend elixir."
end

defmodule Ternlo.Frontend do
  @moduledoc false
  alias Ternlo.{BootstrapLexer, Diagnostic, Layout, Lexer, Node, Parser, TextLiteral, Token}

  def parse(tokens) do
    if BootstrapLexer.frontend?() do
      reply =
        BootstrapLexer.request({:parse, rows(tokens), chunks(tokens, &BootstrapLexer.scan/2)})

      decode(reply)
    else
      tokens |> Layout.logical() |> Parser.parse()
    end
  rescue
    error ->
      if BootstrapLexer.frontend?(), do: raise(Ternlo.FrontendError)
      reraise error, __STACKTRACE__
  end

  def logical(tokens) do
    if BootstrapLexer.frontend?() do
      for token <- BootstrapLexer.request({:layout, rows(tokens)}), do: unpack({:Leaf, token})
    else
      Layout.logical(tokens)
    end
  end

  def chunks(tokens, scan), do: chunks(tokens, %{}, scan)

  # Share only the lexical split and unescaping. Never feed an Elixir expression
  # tree to the candidate. Preserve the original byte and scalar origins.
  defp chunks(tokens, acc, scan) do
    Enum.reduce(tokens, acc, fn
      %Token{kind: kind} = token, known when kind in [:multi, :interpolated] ->
        {_, parts} = TextLiteral.read(token.text, token)

        {entries, nested} =
          Enum.map_reduce(parts, known, fn
            {:text, text}, seen ->
              {{0, TextLiteral.decode(text)}, seen}

            {:expr, index, source}, seen ->
              origin = Lexer.position(token, binary_part(token.text, 0, index))
              result = scan.(source, origin)

              case result do
                {:ok, inner} -> {{1, rows(inner)}, chunks(inner, seen, scan)}
                {:error, [e]} -> {{2, e.code, e.message, e.start, e.stop, e.line, e.column}, seen}
              end
          end)

        Map.put(nested, token.start, entries)

      _, known ->
        known
    end)
  end

  def rows(tokens) do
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
