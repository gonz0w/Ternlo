defmodule Ternlo.BuildSession do
  @moduledoc "One foreground compiler for a fixed project and output directory."

  def run(project, out, verify) do
    IO.puts("ready")
    loop(["--out", out, project], verify, 100)
  end

  defp loop(_, _, 0), do: :ok

  defp loop(args, verify, remaining) do
    case request("") do
      :quit ->
        :ok

      :build ->
        verify.()
        # Never retain process-local checker state across requests.
        result = Task.async(fn -> build(args) end) |> Task.await(:infinity)
        IO.puts(result)
        loop(args, verify, remaining - 1)
    end
  end

  defp request("build\n"), do: :build
  defp request("quit\n"), do: :quit

  defp request(prefix) do
    case IO.binread(:stdio, 1) do
      :eof when prefix == "" ->
        :quit

      <<byte>> when byte != 10 and byte_size(prefix) < 5 ->
        request(<<prefix::binary, byte>>)

      "\n" when prefix in ["build", "quit"] ->
        request(prefix <> "\n")

      _ ->
        IO.puts(:stderr, "Expected build or quit followed by a newline")
        System.halt(1)
    end
  end

  defp build(args) do
    Process.group_leader(self(), Process.whereis(:standard_error))
    Mix.Tasks.Ternlo.Build.run(args)
    "ok"
  rescue
    e in [Mix.Error, File.Error, OptionParser.ParseError, ArgumentError] ->
      IO.puts(:stderr, Exception.message(e))
      "error"
  end
end
