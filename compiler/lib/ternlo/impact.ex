defmodule Ternlo.Impact do
  @moduledoc "Source evidence for suggested tests. Direct indexed calls only."
  alias Ternlo.Analysis

  def report(base, candidate, groups) do
    before = affected(base, groups, "base")
    after_changes = if candidate, do: affected(candidate, shifted(groups), "candidate"), else: []
    rows = before ++ after_changes
    {rows, Enum.filter(rows, & &1.test)}
  end

  # Translate original ranges to the locations of the replacements.
  defp shifted(groups) do
    Map.new(groups, fn {file, edits} ->
      {ranges, _} =
        Enum.map_reduce(Enum.sort(edits), 0, fn {_, a, b, text}, delta ->
          finish = a + delta + byte_size(text)
          {{file, a + delta, finish, text}, finish - b}
        end)

      {file, ranges}
    end)
  end

  defp affected(i, groups, side) do
    # If an edit crosses declarations or touches imports, include the whole file.
    by_file = Enum.group_by(i.declarations, fn {key, _} -> i.defs[key].path end)

    seeds =
      for {file, changes} <- groups,
          {_, a, b, _} <- changes,
          reduce: %{} do
        acc ->
          items = Map.get(by_file, file, [])

          case Enum.find(items, fn {_, {node, _}} -> node.start <= a and b <= node.stop end) do
            nil ->
              Enum.reduce(items, acc, fn {key, _}, m -> Map.put_new(m, key, "edited_file") end)

            {key, _} ->
              Map.put(acc, key, "edited")
          end
      end

    direct =
      for {pos = {file, start}, caller} <- i.calls,
          {target, stop} = i.uses[pos],
          is_binary(target),
          Map.has_key?(i.declarations, target) do
        {target, {caller, file, start, stop}}
      end

    edges = direct |> Enum.sort() |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    seeds = Enum.sort(seeds)

    seen =
      Map.new(seeds, fn {key, reason} ->
        d = i.defs[key]
        {key, row(i, key, side, reason, nil, Analysis.location(i, d.path, d.start, d.stop))}
      end)

    expand(i, side, edges, Map.keys(seen) |> Enum.sort(), seen)
    |> Map.values()
    |> Enum.sort_by(& &1.id)
  end

  defp expand(_, _, _, [], seen), do: seen

  defp expand(i, side, edges, keys, seen) do
    {seen, more} =
      for target <- keys,
          {caller, file, a, b} <- Map.get(edges, target, []),
          reduce: {seen, []} do
        {known, todo} ->
          if Map.has_key?(known, caller) do
            {known, todo}
          else
            r = row(i, caller, side, "caller", target, Analysis.location(i, file, a, b))
            {Map.put(known, caller, r), [caller | todo]}
          end
      end

    expand(i, side, edges, Enum.sort(more), seen)
  end

  defp row(i, key, side, reason, via, evidence) do
    {item, _} = i.declarations[key]

    %{
      id: key,
      side: side,
      reason: reason,
      via: via,
      evidence: evidence,
      test: item.kind == :function and item.fields.attributes != []
    }
  end
end
