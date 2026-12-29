defmodule Mix.Tasks.Ternlo.Verify do
  use Mix.Task
  @shortdoc "Verify a dedicated build directory against locked sources"
  @requirements ["compile"]
  def run([path, dir]) do
    count = Ternlo.Artifacts.verify(path, dir)
    Mix.shell().info("Verified #{count} artifacts")
  end

  def run(_), do: Mix.raise("usage: mix ternlo.verify PATH DIR")
end
