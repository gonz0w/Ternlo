defmodule Ternlo.Checker.Coverage do
  @moduledoc false
  import Ternlo.Checker.Types, except: [specialize: 3]

  # Specialize the matrix on the first column. A wildcard expands into
  # wildcards for the payload. Guarded rows can be unreachable but never cover.
  def check(arms, "Int", _, at) do
    # Maintain a sorted union of closed intervals. Arbitrary Int always
    # requires a fallback, regardless of how large the intervals are.
    result =
      Enum.reduce(arms, [], fn %{fields: f}, seen ->
        p = f.pattern
        if seen == :all, do: fail(p, "E2042", "unreachable match arm")

        case p.kind do
          k when k in [:binding, :wildcard] ->
            if f.guard, do: seen, else: :all

          _ ->
            {lo, hi} =
              case p.kind do
                :interval ->
                  {p.fields.lo, p.fields.hi}

                _ ->
                  v =
                    Ternlo.Literal.value(p.fields.token) *
                      if(p.kind == :negative, do: -1, else: 1)

                  {v, v}
              end

            if Enum.any?(seen, fn {a, b} -> a <= lo and hi <= b end),
              do: fail(p, "E2042", "unreachable match arm")

            if f.guard do
              seen
            else
              Enum.sort([{lo, hi} | seen])
              |> Enum.reduce([], fn
                {a, b}, [{x, y} | rest] when a <= y + 1 -> [{x, max(y, b)} | rest]
                range, acc -> [range | acc]
              end)
            end
        end
      end)

    if result != :all, do: fail(at, "E2041", "incomplete match on Int, add an unguarded fallback")
  end

  def check(arms, type, table, at) do
    {matrix, budget} =
      Enum.reduce(arms, {[], 50_000}, fn %{fields: f}, {rows, budget} ->
        pat = shape(f.pattern)
        {useful, budget} = useful(rows, [pat], [type], table, budget, at)
        if not useful, do: fail(f.pattern, "E2042", "unreachable match arm")
        if f.guard, do: {rows, budget}, else: {[[pat] | rows], budget}
      end)

    # A fallback must not mask future cases of a closed variant. Check
    # explicitly inspected constructor positions, including nested payloads.
    explicit(Enum.map(matrix, &hd/1), type, table, at)
    {missing, _} = useful(matrix, [:any], [type], table, budget, at)

    if missing do
      names =
        for {tag, _} <- constructors(type, table),
            not Enum.any?(matrix, fn [p] -> p == :any or elem(p, 0) == tag end),
            do: tag

      hint =
        if names == [],
          do: "add an unguarded arm for the remaining values",
          else: "missing " <> Enum.join(names, ", ")

      fail(at, "E2041", "incomplete match on #{show(type)}, #{hint}")
    end
  end

  defp explicit(patterns, type, table, at) do
    cases = for {tag, args} <- patterns, do: {tag, args}

    if cases != [] and type not in ["Unit", "Bool"] and base(type) != "List" do
      grouped = Enum.group_by(cases, &elem(&1, 0), &elem(&1, 1))

      Enum.each(constructors(type, table), fn {tag, types} ->
        rows = Map.get(grouped, tag, [])
        if rows == [], do: fail(at, "E2041", "incomplete match on #{show(type)}, missing #{tag}")

        if types != [] do
          Enum.zip(types, Enum.zip_with(rows, & &1))
          |> Enum.each(fn {t, column} -> explicit(column, t, table, at) end)
        end
      end)
    end
  end

  defp constructors({"List", [x]} = xs, _), do: [{"[]", []}, {"cons", [x, xs]}]
  defp constructors({"#tuple", xs}, _), do: [{"tuple", xs}]
  defp constructors("Bool", _), do: [{"true", []}, {"false", []}]
  defp constructors("Unit", _), do: [{"()", []}]
  defp constructors({"Result", [ok, err]}, _), do: [{"Ok", [ok]}, {"Err", [err]}]
  defp constructors({"Option", [t]}, _), do: [{"Some", [t]}, {"None", []}]

  defp constructors({name, _} = t, table),
    do:
      Enum.map(constructors(name, table), fn {tag, args} ->
        {tag, Ternlo.Checker.Types.specialize(table, t, args)}
      end)

  defp constructors(t, table) do
    case table.layouts[t] do
      nil -> Map.get(table.variants, t, [])
      fields -> [{t, Enum.map(fields, &table.records[t][&1])}]
    end
  end

  defp useful(rows, patterns, types, table, budget, at) do
    budget = budget - length(rows) - 1
    if budget < 0, do: fail(at, "E2043", "match analysis limit reached, split this match")

    case {patterns, types} do
      {[], []} ->
        {rows == [], budget}

      {[head | rest], [type | tail]} ->
        ctors = constructors(type, table)
        defaults = for [:any | xs] <- rows, do: xs

        cond do
          head != :any ->
            {tag, args} = head

            payload =
              case List.keyfind(ctors, tag, 0) do
                nil -> []
                {_, ts} -> ts
              end

            useful(
              specialize(rows, tag, length(args)),
              args ++ rest,
              payload ++ tail,
              table,
              budget,
              at
            )

          ctors == [] or length(defaults) == length(rows) ->
            useful(defaults, rest, tail, table, budget, at)

          true ->
            Enum.reduce_while(ctors, {false, budget}, fn {tag, ts}, {_, b} ->
              n = length(ts)

              {found, b} =
                useful(
                  specialize(rows, tag, n),
                  List.duplicate(:any, n) ++ rest,
                  ts ++ tail,
                  table,
                  b,
                  at
                )

              if found, do: {:halt, {true, b}}, else: {:cont, {false, b}}
            end)
        end
    end
  end

  defp specialize(rows, tag, n) do
    Enum.flat_map(rows, fn
      [:any | rest] -> [List.duplicate(:any, n) ++ rest]
      [{^tag, args} | rest] -> [args ++ rest]
      _ -> []
    end)
  end

  defp shape(%{kind: kind}) when kind in [:binding, :wildcard], do: :any
  defp shape(%{kind: :tuple, fields: f}), do: {"tuple", Enum.map(f.items, &shape/1)}

  defp shape(%{kind: k, fields: f}) when k in [:list, :cons] do
    {head, tail} =
      if k == :list,
        do: {f.items, {"[]", []}},
        else: {Enum.drop(f.items, -1), shape(List.last(f.items))}

    Enum.reduce(Enum.reverse(head), tail, fn p, rest -> {"cons", [shape(p), rest]} end)
  end

  defp shape(%{kind: :unit}), do: {"()", []}

  defp shape(%{kind: k, fields: f}) when k in [:constructor, :record_pattern],
    do: {f.name.text, Enum.map(f.args, &shape/1)}

  defp shape(%{kind: :binary_pattern, fields: f}) do
    fields =
      Enum.map(f.segments, fn
        %{kind: :rest} ->
          :rest

        %{fields: seg} ->
          size =
            case seg.size do
              nil ->
                nil

              %{kind: :name, text: name} ->
                Enum.find_index(f.segments, fn part ->
                  part.kind == :segment and part.fields.value.kind == :binding and
                    part.fields.value.fields.name.text == name
                end)

              literal ->
                literal.text
            end

          {seg.format.text, shape(seg.value), size}
      end)

    {{:bytes, fields}, []}
  end

  defp shape(%{kind: :negative, fields: f}), do: {"-" <> digits(f.token.text), []}
  defp shape(%{fields: %{token: %{kind: :int, text: text}}}), do: {digits(text), []}
  defp shape(%{fields: f}), do: {f.token.text, []}

  defp digits(t) do
    case t |> String.replace("_", "") |> String.trim_leading("0") do
      "" -> "0"
      n -> n
    end
  end
end
