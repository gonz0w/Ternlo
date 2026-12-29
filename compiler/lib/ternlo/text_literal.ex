defmodule Ternlo.TextLiteral do
  @moduledoc false
  # Locate interpolation boundaries without evaluating source. Retain original
  # offsets even when indentation and escapes disappear from the output.
  def read(input, loc) do
    multi = String.starts_with?(input, "\"\"\"")
    start = if multi, do: 3, else: 1
    rest = binary_part(input, start, byte_size(input) - start)

    if multi and not String.starts_with?(rest, ["\n", "\r\n"]),
      do: error(loc, "expected newline after opening delimiter")

    {finish, parts} = scan(rest, input, multi, start, start, [], loc)

    if multi do
      body = binary_part(input, 3, finish - 6)
      indent = List.last(:binary.split(body, "\n", [:global]))
      if String.trim(indent) != "", do: error(loc, "closing delimiter must be on its own line")

      trimmed =
        Enum.map(parts, fn
          {:text, txt} -> {:text, trim_lines(txt, indent, loc)}
          part -> part
        end)
        |> List.update_at(0, fn {:text, txt} -> {:text, String.replace_prefix(txt, "\n", "")} end)
        |> List.update_at(-1, fn {:text, txt} -> {:text, String.replace_suffix(txt, "\n", "")} end)

      {finish, trimmed}
    else
      {finish, parts}
    end
  end

  defp trim_lines(txt, indent, loc) do
    [first | lines] = :binary.split(txt, "\n", [:global])

    Enum.join(
      [
        first
        | Enum.map(lines, fn line ->
            cond do
              String.starts_with?(line, indent) -> String.replace_prefix(line, indent, "")
              String.trim(line) == "" -> ""
              true -> error(loc, "insufficient multiline indentation")
            end
          end)
      ],
      "\n"
    )
  end

  defp segment(src, a, b), do: {:text, binary_part(src, a, b - a) |> String.replace("\r\n", "\n")}

  defp scan(rest, src, multi, i, last, acc, loc) do
    case rest do
      "\"\"\"" <> _ when multi ->
        {i + 3, Enum.reverse([segment(src, last, i) | acc])}

      "\"" <> _ when not multi ->
        {i + 1, Enum.reverse([segment(src, last, i) | acc])}

      <<92, c, r::binary>> when c in [92, 34, 110, 116] ->
        scan(r, src, multi, i + 2, last, acc, loc)

      "\\" <> _ ->
        error(loc, "invalid string escape")

      "{{" <> r ->
        scan(r, src, multi, i + 2, last, acc, loc)

      "}}" <> r ->
        scan(r, src, multi, i + 2, last, acc, loc)

      "}" <> _ ->
        error(loc, "unescaped closing brace")

      "{" <> r ->
        n = boundary(r, 0, 0, loc)
        <<code::binary-size(^n), 125, tail::binary>> = r

        if not String.valid?(code),
          do: throw({:lex, Ternlo.Diagnostic.new(loc, "P0002", "invalid UTF-8 in interpolation")})

        next = i + n + 2

        scan(
          tail,
          src,
          multi,
          next,
          next,
          [{:expr, i + 1, code}, segment(src, last, i) | acc],
          loc
        )

      <<c, _::binary>> when c in [10, 13] and not multi ->
        error(loc, "unterminated string")

      <<c::utf8, r::binary>> ->
        scan(r, src, multi, i + byte_size(<<c::utf8>>), last, acc, loc)

      "" ->
        error(loc, "unterminated string")

      _ ->
        throw({:lex, Ternlo.Diagnostic.new(loc, "P0002", "invalid UTF-8 in string")})
    end
  end

  defp boundary("}" <> _, i, 0, _), do: i
  defp boundary("}" <> r, i, d, l), do: boundary(r, i + 1, d - 1, l)
  defp boundary("{" <> r, i, d, l) when d < 128, do: boundary(r, i + 1, d + 1, l)
  defp boundary("{" <> _, _, _, loc), do: error(loc, "interpolation nesting limit exceeded")
  defp boundary("\"" <> r, i, d, l), do: quoted(r, i + 1, d, l)
  defp boundary(<<_, r::binary>>, i, d, l), do: boundary(r, i + 1, d, l)
  defp boundary("", _, _, l), do: error(l, "unterminated interpolation")
  defp quoted(<<92, _, r::binary>>, i, d, l), do: quoted(r, i + 2, d, l)
  defp quoted("\"" <> r, i, d, l), do: boundary(r, i + 1, d, l)
  defp quoted(<<_, r::binary>>, i, d, l), do: quoted(r, i + 1, d, l)
  defp quoted("", _, _, l), do: error(l, "unterminated string in interpolation")
  defp error(loc, msg), do: throw({:lex, Ternlo.Diagnostic.new(loc, "P0006", msg)})

  def decode(txt) do
    escapes = %{
      "\\n" => "\n",
      "\\t" => "\t",
      "\\\\" => "\\",
      "\\\"" => "\"",
      "{{" => "{",
      "}}" => "}"
    }

    Regex.replace(~r/\\.|\{\{|\}\}/, txt, &Map.fetch!(escapes, &1))
  end
end
