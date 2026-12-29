defmodule Mix.Tasks.Ternlo.Release do
  use Mix.Task
  @shortdoc "Package or independently verify an OTP service"
  @requirements ["compile"]

  def run([root, out]), do: report(Ternlo.ServiceRelease.build(root, out))
  def run(["--verify", root, out]), do: report(Ternlo.ServiceRelease.verify(root, out))
  def run(_), do: Mix.raise("usage: mix ternlo.release [--verify] PROJECT OUTPUT")
  defp report(id), do: Mix.shell().info("Verified service release #{id}")
end
