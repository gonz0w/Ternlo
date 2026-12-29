defmodule Mix.Tasks.Ternlo.Parse do
  use Mix.Task
  @shortdoc "Parse a Ternlo file, optionally showing its syntax tree"
  @requirements ["compile"]
  def run([path]), do: parse(path, false)
  def run(["--ast", path]), do: parse(path, true)
  def run(_), do: Mix.raise("usage: mix ternlo.parse [--ast] FILE")

  defp parse(path, show) do
    case Ternlo.parse(Ternlo.CLI.source(path)) do
      {:ok, tree} ->
        if show,
          do: IO.inspect(tree, limit: :infinity, pretty: true),
          else: Mix.shell().info("Parsed #{path} (#{length(tree.fields.items)} items)")

      {:error, errors} ->
        Ternlo.CLI.errors(errors, path)
        Mix.raise("parse failed")
    end
  end
end
