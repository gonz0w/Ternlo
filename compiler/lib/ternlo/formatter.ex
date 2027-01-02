defmodule Ternlo.Formatter do
  @moduledoc "Token-preserving formatting. Refuse a change that affects logical layout."
  alias Ternlo.{BootstrapLexer, Frontend, Node}

  def format(source) do
    with {:ok, tree} <- Ternlo.parse(source),
         {:ok, tokens} <- BootstrapLexer.scan(source) do
      marks = operators(tree, %{})

      result =
        tokens
        |> Enum.reject(&(&1.kind == :eof))
        |> Enum.chunk_by(&(&1.kind == :newline))
        |> Enum.map_reduce([], fn
          [%{kind: :newline} | _] = xs, depth ->
            {String.duplicate("\n", min(2, length(xs))), depth}

          line, depth ->
            indent =
              max(
                length(Enum.dedup(depth)) - if(hd(line).text in [")", "]", "}"], do: 1, else: 0),
                0
              )

            {parts, {next, _}} =
              Enum.map_reduce(line, {depth, nil}, fn t, {d, prev} ->
                delta =
                  cond do
                    t.text in ["(", "[", "{"] -> [t.line | d]
                    t.text in [")", "]", "}"] -> Enum.drop(d, 1)
                    true -> d
                  end

                {[gap(prev, t, marks), t.text], {delta, t}}
              end)

            {[String.duplicate("    ", indent), parts], next}
        end)
        |> elem(0)
        |> IO.iodata_to_binary()
        |> String.trim()
        |> Kernel.<>("\n")

      with {:ok, after_tokens} <- BootstrapLexer.scan(result),
           true <- fingerprint(tokens) == fingerprint(after_tokens),
           {:ok, _} <- Ternlo.parse(result) do
        {:ok, result}
      else
        _ ->
          {:error,
           [
             Ternlo.Diagnostic.new(
               hd(tokens),
               "F1001",
               "formatting would change token boundaries"
             )
           ]}
      end
    end
  end

  defp fingerprint(tokens) do
    shape = fn t -> {t.kind, t.text} end

    {Enum.map(Frontend.logical(tokens), shape),
     for(t <- tokens, t.kind != :newline, do: shape.(t))}
  end

  defp operators(%Node{kind: k, fields: f}, acc) do
    acc = if k in [:unary, :binary_op], do: Map.put(acc, f.op.start, k), else: acc
    Enum.reduce(Map.values(f), acc, &operators/2)
  end

  defp operators(xs, acc) when is_list(xs), do: Enum.reduce(xs, acc, &operators/2)
  defp operators(_, acc), do: acc

  defp gap(nil, _, _), do: ""

  defp gap(a, b, marks) do
    x = a.text
    y = b.text

    cond do
      b.kind in [:doc, :comment] -> "  "
      y in [",", ")", "]", ":", ".", "?", "..="] or x in ["(", "[", ".", "@", "..", "..="] -> ""
      x == "{" and y == "}" -> ""
      marks[a.start] == :unary -> ""
      marks[a.start] == :binary_op or marks[b.start] == :binary_op -> " "
      y == "<" and (a.kind in [:type, :name] or x in ["impl", "<"]) -> ""
      x == "<" or y == ">" -> ""
      y == "(" and (a.kind in [:type, :name] or x in [">", ")", "fn", "?"]) -> ""
      x == "bytes" and y == "[" -> ""
      true -> " "
    end
  end

  def run(path, check) do
    paths =
      if Ternlo.Ecosystem.active?(path),
        do: Ternlo.Ecosystem.local_files(path),
        else: Ternlo.Workspace.files(path)

    edits =
      for file <- paths,
          source = Ternlo.CLI.source(file),
          new = formatted(file, source),
          new != source,
          do: {file, new}

    if check and edits != [],
      do: Mix.raise("Formatting required in " <> Enum.map_join(edits, ", ", &elem(&1, 0)))

    for {file, new} <- edits do
      if File.lstat!(file).type != :regular,
        do: Mix.raise("Refusing to replace linked source #{file}")

      File.write!(file, new)
    end

    IO.puts("#{length(paths)} checked, #{length(edits)} formatted")
  end

  defp formatted(file, source) do
    case format(source) do
      {:ok, new} ->
        new

      {:error, ds} ->
        Ternlo.CLI.errors(ds, file)
        Mix.raise("Cannot format invalid input")
    end
  end
end
