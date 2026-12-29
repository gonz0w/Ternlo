defmodule Ternlo.Metadata do
  @moduledoc "Canonical JSON for lockfiles and build metadata. VM atom allocation order varies."
  def encode(map) when is_map(map) do
    fields = map |> Enum.map(fn {k, v} -> {to_string(k), v} end) |> Enum.sort_by(&elem(&1, 0))
    "{" <> Enum.map_join(fields, ",", fn {k, v} -> JSON.encode!(k) <> ":" <> encode(v) end) <> "}"
  end

  def encode(xs) when is_list(xs), do: "[" <> Enum.map_join(xs, ",", &encode/1) <> "]"
  def encode(v), do: JSON.encode!(v)
end
