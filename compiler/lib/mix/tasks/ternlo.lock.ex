defmodule Mix.Tasks.Ternlo.Lock do
  use Mix.Task
  @shortdoc "Resolve local isolated packages and write a deterministic project.lock"
  @requirements ["compile"]
  def run([root]) do
    if Ternlo.Ecosystem.active?(root),
      do: Ternlo.PackageCLI.run(["resolve", root]),
      else: Mix.shell().info("Locked SHA-256 #{Ternlo.Packages.lock(root)}")
  end

  def run(_), do: Mix.raise("usage: mix ternlo.lock ROOT")
end
