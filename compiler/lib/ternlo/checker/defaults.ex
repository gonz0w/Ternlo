defmodule Ternlo.Checker.Defaults do
  @moduledoc "Match call arguments to slots, retaining written evaluation order."
  import Ternlo.Checker.Types

  def slots(params, args, at) do
    required = Enum.count(params, &is_nil(&1.fields.default))
    labels = Map.new(Enum.with_index(params), fn {p, i} -> {p.fields.name.text, i} end)

    indices =
      Enum.with_index(args)
      |> Enum.map(fn {arg, i} ->
        cond do
          i < required and arg.kind != :named ->
            i

          i >= required and arg.kind == :named ->
            name = arg.fields.name.text
            slot = Map.get(labels, name, -1)
            if slot < required, do: fail(arg, "E1003", "unknown optional parameter '#{name}'")
            slot

          true ->
            fail(
              arg,
              "E1003",
              "supply required arguments by position and optional overrides by name"
            )
        end
      end)

    if length(args) < required or Enum.uniq(indices) != indices,
      do: fail(at, "E1003", "missing or repeated argument")

    indices
  end

  def value(%{kind: :named, fields: f}), do: f.value
  def value(n), do: n
end
