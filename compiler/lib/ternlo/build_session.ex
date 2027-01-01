defmodule Ternlo.BuildSession do
  @moduledoc "One foreground compiler for a fixed project and output directory."

  def run(project, out, verify, "snapshot-session") do
    Ternlo.CodegenWorker.with_worker(fn worker ->
      # The worker has already compiled its script. Load even the modules
      # the first request would otherwise resolve lazily from the checkout.
      ebin = Application.app_dir(:ternlo, "ebin")
      modules = Application.spec(:ternlo, :modules)
      :ok = :code.ensure_modules_loaded(modules)

      for mod <- modules do
        path = Path.join(ebin, "#{mod}.beam")
        ^path = List.to_string(:code.which(mod))
      end

      Ternlo.VM.pin_runtime(modules)
      verify.()
      true = Code.delete_path(ebin)
      start(project, out, fn -> :ok end, worker)
    end)
  end

  def run(project, out, verify, "worker-session") do
    Ternlo.CodegenWorker.with_worker(fn worker -> start(project, out, verify, worker) end)
  end

  def run(project, out, verify, "session"), do: start(project, out, verify, nil)

  defp start(project, out, verify, worker) do
    IO.puts("ready")
    loop(["--out", out, project], verify, worker, 100)
  end

  defp loop(_, _, _, 0), do: :ok

  defp loop(args, verify, worker, remaining) do
    case request("") do
      :quit ->
        :ok

      :build ->
        verify.()
        # Never retain process-local checker state across requests.
        result = Task.async(fn -> build(args, worker) end) |> Task.await(:infinity)
        IO.puts(result)
        if worker && result == "error", do: throw(:session_failed)
        loop(args, verify, worker, remaining - 1)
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
        throw(:session_failed)
    end
  end

  defp build(args, worker) do
    Process.group_leader(self(), Process.whereis(:standard_error))
    Mix.Tasks.Ternlo.Build.build(args, worker)
    "ok"
  rescue
    e in [Mix.Error, File.Error, OptionParser.ParseError, ArgumentError] ->
      IO.puts(:stderr, Exception.message(e))
      "error"
  end
end
