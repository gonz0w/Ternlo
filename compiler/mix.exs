defmodule Ternlo.MixProject do
  use Mix.Project

  def application, do: [extra_applications: [:crypto]]

  def project do
    [
      app: :ternlo,
      version: "0.1.0-dev",
      elixir: "~> 1.20",
      deps: [],
      aliases: ["ternlo.bootstrap": &bootstrap/1]
    ]
  end

  # Keep compiler diagnostics off the CLI output stream, including cold builds.
  defp bootstrap([_, "build" | _] = args) do
    leader = Process.group_leader()

    try do
      Process.group_leader(self(), Process.whereis(:standard_error))
      Mix.Task.run("compile", ["--warnings-as-errors"])
    after
      Process.group_leader(self(), leader)
    end

    apply(Ternlo.Tool, :main, [args])
  end
end
