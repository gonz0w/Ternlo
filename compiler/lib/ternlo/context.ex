defmodule Ternlo.Context do
  @moduledoc "Task-ranked, byte-bounded context for a saved project or bootstrap checkout."
  alias Ternlo.{Analysis, ContextHints, Metadata, Packages}

  @order %{
    "inspect" => ~w(diagnostic signature dependency caller test example),
    "change" => ~w(diagnostic signature caller test dependency example),
    "test" => ~w(diagnostic signature test example caller dependency),
    "diagnose" => ~w(diagnostic signature dependency example test caller)
  }

  def fetch(path, subject, options \\ []) do
    opts = Map.new(options)
    task = Map.get(opts, :task, "inspect")
    budget = Map.get(opts, :budget, 4096)

    if is_binary(subject) and byte_size(subject) in 1..256 and Map.has_key?(@order, task) and
         budget in 256..65536 and Map.keys(opts) -- [:budget, :task, :cursor] == [] and
         map_size(opts) == length(options) and is_binary(Map.get(opts, :cursor, "")) do
      with {status, rows, identity} when is_list(rows) <- collect(Path.expand(path), subject) do
        order = @order[task]

        ranked =
          Enum.sort_by(rows, fn r ->
            {Enum.find_index(order, &(&1 == r.kind)), r.path, r.line, Map.get(r, :id)}
          end)

        token = Packages.digest(Metadata.encode([subject, task, identity, ranked]))
        page(status, ranked, token, opts[:cursor], budget)
      end
    else
      Analysis.error("invalid_options")
    end
  end

  defp collect(path, subject) do
    if ContextHints.bootstrap?(subject) do
      ContextHints.bootstrap(path, subject)
    else
      case Analysis.open(path) do
        {:ok, i} ->
          application(i, subject)

        {1, %{diagnostics: ds}} ->
          rows =
            for d <- ds do
              %{
                kind: "diagnostic",
                origin: "checked",
                path: d.path,
                id: d.code,
                line: d.range && d.range.start.line + 1,
                text: d.explanation
              }
            end

          {1, rows, "rejected"}

        other ->
          other
      end
    end
  end

  defp application(i, key) do
    if Map.has_key?(i.declarations, key) do
      adjacent =
        for {pos, owner} <- i.calls,
            {target, _} = i.uses[pos],
            Map.has_key?(i.declarations, target),
            owner != target and (owner == key or target == key),
            into: MapSet.new() do
          if owner == key do
            {"dependency", target}
          else
            {node, _} = i.declarations[owner]

            kind =
              if node.kind == :function and node.fields.attributes != [],
                do: "test",
                else: "caller"

            {kind, owner}
          end
        end

      rows =
        for {kind, name} <- [{"signature", key} | MapSet.to_list(adjacent)] do
          d = i.defs[name]
          loc = Analysis.location(i, d.path, d.start, d.stop)

          %{
            kind: kind,
            id: name,
            origin: "checked",
            line: loc.range.start.line + 1,
            path: loc.path,
            text: if(d.kind == :function, do: d.sig, else: d.name)
          }
        end

      {0, rows ++ ContextHints.example(i.root, i.defs[key].name), i.snapshot}
    else
      Analysis.error("not_found")
    end
  end

  defp page(status, rows, token, cursor, budget) do
    total = length(rows)

    start =
      case cursor do
        nil ->
          0

        value ->
          case Integer.parse(value) do
            {n, "." <> ^token} when n > 0 and n < total -> n
            _ -> :stale
          end
      end

    if start == :stale do
      Analysis.error("stale_cursor")
    else
      rest = Enum.drop(rows, start)
      # Account for the JSON envelope, commas and the continuation handle.
      build = fn count ->
        more = start + count < total

        %{
          schema: 1,
          units: "utf8_bytes",
          coverage: "partial",
          items: [],
          omitted: total - start - count,
          next: if(more, do: "#{start + count}." <> token)
        }
      end

      {count, _} =
        Enum.reduce_while(rest, {0, 0}, fn row, {n, bytes} = acc ->
          size = bytes + byte_size(JSON.encode!(row)) + if(n == 0, do: 0, else: 1)

          if size + byte_size(JSON.encode!(build.(n + 1))) <= budget,
            do: {:cont, {n + 1, size}},
            else: {:halt, acc}
        end)

      if count == 0,
        do: Analysis.error("budget_too_small"),
        else: {status, %{build.(count) | items: Enum.take(rest, count)}}
    end
  end
end
