defmodule Ternlo.ContextHints do
  @moduledoc false
  # Keep this small map synchronized with the bootstrap dependency inventory.
  @routes %{
    "compiler:frontend" => ~w(lib/ternlo/frontend.ex lib/ternlo/bootstrap_lexer.ex
                              test/bootstrap_frontend_test.exs test/tools/bootstrap_frontend.py),
    "compiler:checker" => ~w(lib/ternlo/checker.ex lib/ternlo/checker/obligations.ex
                             lib/ternlo/checker/symbols.ex test/checker_test.exs),
    "compiler:editor" => ~w(lib/ternlo/editor.ex lib/ternlo/workspace.ex test/tools_test.exs
                            test/tools/lsp.py),
    "compiler:backend" => ~w(lib/ternlo/backend.ex test/backend_test.exs)
  }
  @diagnostics ~w(lib/ternlo/tool.ex lib/ternlo/lexer.ex lib/ternlo/parser.ex
                   test/diagnostics_json_test.exs test/frontend_test.exs) ++
                 @routes["compiler:checker"]

  def bootstrap?(subject),
    do: String.starts_with?(subject, "compiler:") or Regex.match?(~r/\A[EP][0-9]{4}\z/, subject)

  def bootstrap(root, subject) do
    route = String.starts_with?(subject, "compiler:")
    files = if route, do: Map.get(@routes, subject, []), else: @diagnostics

    links =
      for path <- files,
          data = read(root, path),
          line = if(route, do: 1, else: find(data, subject)) do
        kind = if String.starts_with?(path, "test/"), do: "test", else: "dependency"
        {%{kind: kind, origin: "hint", path: path, line: line}, Ternlo.Packages.digest(data)}
      end

    if links == [] do
      Ternlo.Analysis.error("not_found")
    else
      {rows, digests} = Enum.unzip(links)

      help =
        if route,
          do: [],
          else: [
            %{
              kind: "diagnostic",
              id: subject,
              origin: "hint",
              path: nil,
              line: nil,
              text: Ternlo.Help.explain(subject)
            }
          ]

      {0, help ++ rows, digests}
    end
  end

  def example(root, name) do
    with data when is_binary(data) <- read(root, "README.md"),
         line when is_integer(line) <- find(data, "." <> name <> "(") do
      [%{kind: "example", origin: "hint", path: "README.md", line: line}]
    else
      _ -> []
    end
  end

  defp find(data, text) do
    case :binary.match(data, text) do
      {pos, _} -> length(:binary.matches(binary_part(data, 0, pos), "\n")) + 1
      :nomatch -> nil
    end
  end

  defp read(root, path) do
    file = Path.join(root, path)

    with true <- Path.safe_relative(path, root) == {:ok, path},
         {:ok, %{type: :regular, size: n}} when n <= 1_048_576 <- File.lstat(file),
         {:ok, data} <- File.read(file),
         do: data,
         else: (_ -> nil)
  end
end
