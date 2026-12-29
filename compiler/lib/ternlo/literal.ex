defmodule Ternlo.Literal do
  @moduledoc false
  def value(%{kind: k, text: t} = tok) when k in [:float, :decimal] do
    if byte_size(t) > 4096,
      do: Ternlo.Checker.Types.fail(tok, "E2201", "number exceeds digit budget")

    clean = String.replace(t, "_", "")

    case k do
      :float ->
        try do
          String.to_float(clean)
        rescue
          ArgumentError -> Ternlo.Checker.Types.fail(tok, "E2201", "Float outside binary64 range")
        end

      :decimal ->
        [whole, frac] = String.split(String.trim_trailing(clean, "d"), ".")
        {:"$decimal", String.to_integer(whole <> frac), byte_size(frac)}
    end
  end

  def value(%{kind: :int, text: text} = t) do
    if byte_size(text) > 4096,
      do: Ternlo.Checker.Types.fail(t, "E2201", "integer literal exceeds digit budget")

    text |> String.replace("_", "") |> String.to_integer()
  end

  def value(%{kind: :keyword, text: t}), do: t == "true"
  def value(%{kind: :raw, text: t}), do: binary_part(t, 2, byte_size(t) - 3)

  def value(%{kind: :string, text: t}) do
    Ternlo.TextLiteral.decode(binary_part(t, 1, byte_size(t) - 2))
  end
end
