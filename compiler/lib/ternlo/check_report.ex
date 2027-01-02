defmodule Ternlo.CheckReport do
  @moduledoc "Version 1 machine diagnostics from the same offline checks as the CLI."
  alias Ternlo.{CLI, Editor, Help}

  def check(path, mode) do
    Ternlo.BootstrapLexer.with_frontend(mode, fn -> check(path) end)
  rescue
    error in Ternlo.FrontendError ->
      IO.puts(:stderr, Exception.message(error))
      unavailable()
  end

  def check(path) do
    path = Path.expand(path)
    root = if File.dir?(path), do: path, else: Path.dirname(path)

    case CLI.check_result(path) do
      {:ok, _} ->
        report(0, [])

      {:error, file, ds, source} ->
        report(1, diagnostics(root, file, source, ds))
    end
  rescue
    _ in [Mix.Error, File.Error, ArgumentError] -> unavailable()
  end

  defp unavailable do
    report(2, [
      %{
        code: "input_unavailable",
        phase: "input",
        severity: "error",
        path: nil,
        range: nil,
        message: "Check the input and offline approvals."
      }
    ])
  end

  defp report(status, errors) do
    {status, %{schema: 1, units: "utf-16", complete: status == 0, diagnostics: errors}}
  end

  def diagnostics(root, file, source, errors) do
    relative = Path.relative_to(file, root)
    path = if Path.type(relative) == :relative, do: relative

    for d <- errors do
      range =
        if is_binary(source) and String.valid?(source),
          do: Editor.range(source, d.start, d.stop)

      %{
        path: path,
        range: range,
        severity: "error",
        code: d.code,
        phase: if(String.starts_with?(d.code, "P"), do: "parse", else: "check"),
        message: d.message,
        explanation: Help.explain(d.code),
        explain: ["ternlo", "explain", d.code]
      }
    end
  end
end
