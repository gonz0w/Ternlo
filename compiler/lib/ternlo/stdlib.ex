defmodule Ternlo.Stdlib do
  @moduledoc "The bundled standard packages. SQL operation names come from the project schema."
  @groups %{
    "collections" => ~w(std.list std.map std.set std.vector),
    "values" => ~w(std.text std.decimal std.json),
    "testing" => ~w(std.assert std.task),
    "web" => ~w(std.http std.db std.sql std.cluster)
  }
  @sources (for name <- ~w(query simulation sequence journal event mailbox), into: %{} do
              path = Path.expand("../../priv/stdlib/#{name}.ternlo", __DIR__)
              @external_resource path
              {"std." <> name, {path, File.read!(path)}}
            end)
  def sources, do: @sources

  def groups,
    do:
      @groups
      |> Map.update!("collections", &(&1 ++ ["std.sequence", "std.journal", "std.mailbox"]))
      |> Map.update!("values", &(&1 ++ ["std.event"]))
      |> Map.update!("testing", &(&1 ++ ["std.simulation"]))
      |> Map.update!("web", &(&1 ++ ["std.query"]))

  @stdlib %{
    "std.list" => ~w(map filter fold traverse reverse length first sum take drop any all zip),
    "std.map" => ~w(get put remove contains keys values size),
    "std.set" => ~w(contains insert remove size to_list from_list union intersection difference),
    "std.vector" => ~w(from_list to_list length get),
    "std.text" => ~w(byte_length scalar_count grapheme_count split_first_scalar),
    "std.decimal" => ~w(scale divide),
    "std.assert" => ~w(equal fail property schedules),
    "std.task" => ~w(all await retry parallel),
    "std.cluster" => ~w(classify classifier),
    "std.http" => ~w(request),
    "std.db" => ~w(transaction),
    "std.json" => ~w(decode encode integer string object boolean array)
  }

  def modules, do: @groups |> Map.values() |> List.flatten()
  def operations(queries), do: Map.put(@stdlib, "std.sql", Map.keys(queries))
end
