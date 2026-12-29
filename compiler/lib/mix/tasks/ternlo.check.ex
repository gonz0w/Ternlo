defmodule Mix.Tasks.Ternlo.Check do
  use Mix.Task
  @shortdoc "Parse and semantically check Ternlo sources"
  @requirements ["compile"]

  def run([path]) do
    for entry <- Ternlo.CLI.check(path) do
      items = entry.checked.tree.fields.items

      count =
        Enum.count(items, &(&1.kind == :function and not Map.get(&1.fields, :callback, false)))

      actors = Enum.count(items, &(&1.kind in [:actor, :persistent]))
      trees = Enum.count(items, &(&1.kind == :supervisor))

      Mix.shell().info(
        "Checked #{entry.path} (#{count} functions, #{actors} actors, #{trees} supervisors)"
      )
    end
  end

  def run(_), do: Mix.raise("usage: mix ternlo.check PATH")
end
