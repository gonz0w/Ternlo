defmodule Mix.Tasks.Ternlo.Test do
  use Mix.Task
  @shortdoc "Compile and execute Ternlo @test functions on stock OTP"
  @requirements ["compile"]

  def run([path]) do
    artifacts = Ternlo.CLI.compile(path, :test)
    {log, status} = Ternlo.TestRunner.run(artifacts)
    Mix.shell().info(String.trim_trailing(log))
    if status != 0, do: Mix.raise("Ternlo test run failed")
    count = Enum.sum_by(artifacts, &length(&1.manifest.tests))
    Mix.shell().info("#{count} tests passed")
  end

  def run(_), do: Mix.raise("usage: mix ternlo.test PATH")
end
