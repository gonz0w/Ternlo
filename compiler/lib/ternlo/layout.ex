defmodule Ternlo.Layout do
  @moduledoc "Converts physical newlines to logical breaks. A nested block restores line sensitivity."
  @continued [
    "{",
    ",",
    ":",
    "=",
    "=>",
    "->",
    "|>",
    "!",
    "&&",
    "||",
    "==",
    "!=",
    "<=",
    ">=",
    "+",
    "-",
    "*",
    "/",
    "%",
    ".",
    "..",
    "..=",
    "<"
  ]

  def logical(tokens) do
    tokens
    |> Enum.reject(&(&1.kind in [:doc, :comment]))
    |> walk([], nil, [])
  end

  defp walk([], _, _, out), do: Enum.reverse(out)

  defp walk([%{kind: :newline} = nl | rest], stack, pending, out),
    do: walk(rest, stack, pending || nl, out)

  defp walk([token | rest], stack, pending, out) do
    out = if pending && separate?(out, token, stack), do: [pending | out], else: out

    stack =
      case token.text do
        x when x in ["(", "[", "{"] -> [x | stack]
        x when x in [")", "]", "}"] -> Enum.drop(stack, 1)
        _ -> stack
      end

    walk(rest, stack, nil, [token | out])
  end

  defp separate?([], _, _), do: false
  defp separate?(_, _, [open | _]) when open in ["(", "["], do: false

  defp separate?([prev | _], next, _) do
    prev.text not in @continued and next.text not in ["}", "|>", ".", "else", "", ">"]
  end
end
