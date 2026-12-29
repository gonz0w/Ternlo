defmodule Ternlo.Lexer do
  @moduledoc "Scans UTF-8 without interning user names. Retains comments and physical newlines."
  alias Ternlo.{Token, Diagnostic}

  @keywords ~w(module import as pub opaque type interface impl for fn pure actor let if else match in using break continue const where true false)
  @operators ["..=", "..", "=>", "->", "|>", "||", "&&", "==", "!=", "<=", ">="]
  @single ~c"(){}[],.:@+-*/%!?=<>|"
  @max_bytes 1_048_576
  @max_tokens 100_000
  @max_depth 128

  def max_bytes, do: @max_bytes

  def scan(source, start \\ %{line: 1, column: 1, start: 0, stop: 0}) when is_binary(source) do
    if byte_size(source) > @max_bytes, do: fail(start, "P0001", "source exceeds 1 MiB")
    scan(source, start, [], 0, 0)
  catch
    {:lex, error} -> {:error, [error]}
  end

  defp scan(<<>>, loc, acc, _, _), do: {:ok, Enum.reverse([token(loc, :eof, "") | acc])}

  defp scan(_, loc, _, count, _) when count >= @max_tokens,
    do: fail(loc, "P0001", "token limit exceeded")

  defp scan(<<c, tail::binary>>, loc, acc, count, depth) when c in [32, 9] do
    scan(tail, advance(loc, 1, 1), acc, count, depth)
  end

  defp scan(input, loc, acc, count, depth) do
    {kind, n} = take(input, loc)
    <<text::binary-size(^n), tail::binary>> = input

    next_depth =
      case text do
        x when x in ["(", "[", "{"] -> depth + 1
        x when x in [")", "]", "}"] -> max(0, depth - 1)
        _ -> depth
      end

    if next_depth > @max_depth, do: fail(loc, "P0001", "nesting limit exceeded")

    next =
      case kind do
        :newline ->
          %{loc | start: loc.start + n, stop: loc.start + n, line: loc.line + 1, column: 1}

        x when x in [:multi, :interpolated] ->
          position(loc, text)

        x when x in [:string, :raw, :comment, :doc] ->
          advance(loc, n, scalar_count(text, 0))

        _ ->
          advance(loc, n, n)
      end

    scan(tail, next, [token(loc, kind, text) | acc], count + 1, next_depth)
  end

  defp token(loc, kind, text),
    do:
      struct!(Token, Map.merge(loc, %{kind: kind, text: text, stop: loc.start + byte_size(text)}))

  defp scalar_count("", n), do: n
  defp scalar_count(<<_::utf8, r::binary>>, n), do: scalar_count(r, n + 1)

  defp advance(loc, n, cols),
    do: %{loc | start: loc.start + n, stop: loc.start + n, column: loc.column + cols}

  def position(loc, text) do
    lines = :binary.split(text, "\n", [:global])
    n = length(lines) - 1
    col = if n == 0, do: loc.column, else: 1
    off = loc.start + byte_size(text)
    %{line: loc.line + n, column: col + scalar_count(List.last(lines), 0), start: off, stop: off}
  end

  defp take("\r\n" <> _, _), do: {:newline, 2}
  defp take("\n" <> _, _), do: {:newline, 1}

  defp take("//" <> _ = input, loc) do
    n =
      case :binary.match(input, ["\n", "\r"]) do
        :nomatch -> byte_size(input)
        {i, _} -> i
      end

    if not String.valid?(binary_part(input, 0, n)),
      do: fail(loc, "P0002", "invalid UTF-8 in comment")

    {if(String.starts_with?(input, "///"), do: :doc, else: :comment), n}
  end

  defp take("r\"" <> rest, loc), do: {:raw, quoted(rest, 2, true, loc)}

  defp take("\"" <> _ = input, loc) do
    {n, parts} = Ternlo.TextLiteral.read(input, loc)

    kind =
      cond do
        length(parts) > 1 -> :interpolated
        String.starts_with?(input, "\"\"\"") -> :multi
        true -> :string
      end

    {kind, n}
  end

  defp take(<<first, rest::binary>> = input, _)
       when first in ?A..?Z or first in ?a..?z or first == ?_ do
    n = word(rest, 1)

    kind =
      cond do
        first in ?A..?Z -> :type
        first == ?_ and n == 1 -> :wildcard
        binary_part(input, 0, n) in @keywords -> :keyword
        true -> :name
      end

    {kind, n}
  end

  defp take(<<first, rest::binary>> = input, loc) when first in ?0..?9 do
    n = word(rest, 1)

    digits = binary_part(input, 0, n)

    fraction =
      case input do
        <<_::binary-size(^n), ?., c, tail::binary>> when c in ?0..?9 -> word(tail, n + 2)
        _ -> nil
      end

    cond do
      fraction != nil ->
        spelling = binary_part(input, 0, fraction)

        unless Regex.match?(~r/^[0-9]+(?:_[0-9]+)*\.[0-9]+(?:_[0-9]+)*d?$/, spelling),
          do: fail(loc, "P0004", "invalid fractional literal")

        {if(String.ends_with?(spelling, "d"), do: :decimal, else: :float), fraction}

      Regex.match?(~r/^[0-9]+(?:_[0-9]+)*$/, digits) ->
        {:int, n}

      Regex.match?(~r/^[0-9]{1,8}(ms|s)$/, digits) ->
        {:duration, n}

      true ->
        fail(loc, "P0004", "expected numeric digits with single separators")
    end
  end

  for op <- @operators do
    defp take(unquote(op) <> _, _), do: {:symbol, unquote(byte_size(op))}
  end

  defp take(<<c, _::binary>>, _) when c in @single, do: {:symbol, 1}
  defp take(<<_::utf8, _::binary>>, loc), do: fail(loc, "P0003", "unexpected character")
  defp take(_, loc), do: fail(loc, "P0002", "invalid UTF-8")

  defp word(<<c, rest::binary>>, n) when c in ?A..?Z or c in ?a..?z or c in ?0..?9 or c == ?_,
    do: word(rest, n + 1)

  defp word(_, n), do: n

  defp quoted("\"" <> _, n, _, _), do: n + 1

  defp quoted(<<c, _::binary>>, _, _, loc) when c in [10, 13],
    do: fail(loc, "P0006", "unterminated string")

  defp quoted("", _, _, loc), do: fail(loc, "P0006", "unterminated string")

  defp quoted(<<c::utf8, rest::binary>>, n, raw, loc),
    do: quoted(rest, n + byte_size(<<c::utf8>>), raw, loc)

  defp quoted(_, _, _, loc), do: fail(loc, "P0002", "invalid UTF-8 in string")

  defp fail(loc, code, message), do: throw({:lex, Diagnostic.new(loc, code, message)})
end
