defmodule Ternlo.Checker.Core do
  @moduledoc "Closed set of compiler-supported library signatures."
  import Ternlo.Checker.Types

  def library?(name), do: case_library(String.split(name, "."))

  @stdlib Ternlo.Stdlib.modules()
  defp case_library(["std", mod, _]), do: ("std." <> mod) in @stdlib

  defp case_library(_), do: false

  def signature(name, at) do
    x = make_ref()
    y = make_ref()
    xs = {"List", [x]}

    map = {"Map", [x, y]}
    set = {"Set", [x]}
    vector = {"Vector", [x]}

    case name do
      "std.db.transaction" ->
        result = {"Result", [x, "ServiceError"]}
        {["Database", {"fn", ["Database", result]}, "Deadline"], result}

      "std.cluster.classifier" ->
        {["Database"], {"Result", ["RemoteClassifier", "ServiceError"]}}

      "std.task.parallel" ->
        r = {"Result", [x, "ServiceError"]}
        {[{"List", [{"fn", ["Deadline", r]}]}, "Deadline"], {"Result", [xs, "ServiceError"]}}

      "std.task.all" ->
        {[{"List", [{"pure fn", [x]}]}, "Deadline"], {"Result", [xs, "ServiceError"]}}

      "std.task.await" ->
        {[{"pure fn", [x]}, "Deadline"], {"Result", [x, "ServiceError"]}}

      "std.task.retry" ->
        r = {"Result", [x, "ServiceError"]}
        {["Int", "Deadline", {"fn", ["Deadline", r]}], r}

      "std.assert.property" ->
        {["Int", "Int", {"pure fn", ["Int", "Bool"]}], "Unit"}

      "std.assert.schedules" ->
        {[xs, y, {"pure fn", [y, x, y]}, {"pure fn", [y, "Bool"]}], "Unit"}

      n when n in ["std.list.take", "std.list.drop"] ->
        {[xs, "Int"], xs}

      n when n in ["std.list.all", "std.list.any"] ->
        {[xs, {"pure fn", [x, "Bool"]}], "Bool"}

      "std.list.zip" ->
        {[xs, {"List", [y]}], {"List", [{"#tuple", [x, y]}]}}

      "std.cluster.classify" ->
        {["Database", "Int", "Int", "Deadline"], {"Result", ["Bool", "ServiceError"]}}

      "std.http.request" ->
        {["HttpClient", "String", "String", "Json", "Deadline"],
         {"Result", [{"#tuple", ["Int", "Json"]}, "ServiceError"]}}

      "std.json.decode" ->
        {["String"], {"Result", ["Json", "ServiceError"]}}

      "std.json.encode" ->
        {["Json"], {"Result", ["String", "ServiceError"]}}

      "std.json.object" ->
        {["Json"], {"Option", [{"Map", ["String", "Json"]}]}}

      "std.json.integer" ->
        {["Json"], {"Option", ["Int"]}}

      "std.json.string" ->
        {["Json"], {"Option", ["String"]}}

      "std.json.array" ->
        {["Json"], {"Option", [{"List", ["Json"]}]}}

      "std.json.boolean" ->
        {["Json"], {"Option", ["Bool"]}}

      "std.decimal.scale" ->
        {["Decimal"], "Int"}

      "std.decimal.divide" ->
        {["Decimal", "Decimal", "Int", "String"], {"Option", ["Decimal"]}}

      "std.map.get" ->
        {[map, x], {"Option", [y]}}

      "std.map.put" ->
        {[map, x, y], map}

      "std.map.remove" ->
        {[map, x], map}

      "std.map.contains" ->
        {[map, x], "Bool"}

      "std.map.keys" ->
        {[map], xs}

      "std.map.values" ->
        {[map], {"List", [y]}}

      "std.map.size" ->
        {[map], "Int"}

      "std.set.contains" ->
        {[set, x], "Bool"}

      "std.set.insert" ->
        {[set, x], set}

      "std.set.remove" ->
        {[set, x], set}

      "std.set.size" ->
        {[set], "Int"}

      "std.set.to_list" ->
        {[set], xs}

      "std.set.from_list" ->
        {[xs], set}

      op when op in ~w(std.set.union std.set.intersection std.set.difference) ->
        {[set, set], set}

      "std.vector.from_list" ->
        {[xs], vector}

      "std.vector.to_list" ->
        {[vector], xs}

      "std.vector.length" ->
        {[vector], "Int"}

      "std.vector.get" ->
        {[vector, "Int"], {"Option", [x]}}

      "std.text.split_first_scalar" ->
        {["String"], {"Option", [{"#tuple", ["Int", "String", "String"]}]}}

      op when op in ~w(std.text.byte_length std.text.scalar_count std.text.grapheme_count) ->
        {["String"], "Int"}

      "std.list.traverse" ->
        error = make_ref()
        {[xs, {"pure fn", [x, {"Result", [y, error]}]}], {"Result", [{"List", [y]}, error]}}

      "std.list.map" ->
        {[xs, {"pure fn", [x, y]}], {"List", [y]}}

      "std.list.filter" ->
        {[xs, {"pure fn", [x, "Bool"]}], xs}

      "std.list.fold" ->
        {[xs, y, {"pure fn", [y, x, y]}], y}

      "std.list.reverse" ->
        {[xs], xs}

      "std.list.length" ->
        {[xs], "Int"}

      "std.list.first" ->
        {[xs], {"Option", [x]}}

      "std.list.sum" ->
        {[{"List", ["Int"]}], "Int"}

      "std.assert.equal" ->
        {[x, x], "Unit"}

      "std.assert.fail" ->
        {["String"], "Unit"}

      _ ->
        fail(at, "E1004", "unknown library operation #{name}")
    end
  end

  def comparable?(t, table, seen \\ MapSet.new()) do
    key = base(t)

    case t do
      t when t in ~w(Int Float Decimal Bool Unit String Bytes) ->
        true

      {k, args} when k in ["List", "Option", "Map", "Set", "Vector", "#tuple"] ->
        Enum.all?(args, &comparable?(&1, table, seen))

      _ ->
        cond do
          Map.has_key?(table.refinements, t) ->
            true

          not MapSet.member?(table.equal, key) ->
            false

          MapSet.member?(seen, key) ->
            true

          true ->
            fields = Map.values(Map.get(table.records, key, %{}))
            payload = Enum.flat_map(Map.get(table.variants, key, []), &elem(&1, 1))

            specialize(table, t, fields ++ payload)
            |> Enum.all?(&comparable?(&1, table, MapSet.put(seen, key)))
        end
    end
  end

  def key?({"#tuple", xs}), do: Enum.all?(xs, &key?/1)
  def key?(t), do: t in ["Int", "Byte", "String", "Bool"]

  def literal_key(%{kind: :literal, fields: f}), do: Ternlo.Literal.value(f.token)
  def literal_key(%{kind: :group, fields: f}), do: literal_key(hd(f.items))

  def literal_key(%{kind: :tuple, fields: f}),
    do: List.to_tuple(Enum.map(f.items, &literal_key/1))

  def literal_key(%{
        kind: :unary,
        fields: %{op: %{text: "-"}, value: %{kind: :literal, fields: %{token: %{kind: :int} = t}}}
      }),
      do: -Ternlo.Literal.value(t)

  def literal_key(n),
    do: fail(n, "E8001", "map keys must be literals, use map.put for dynamic keys")

  def check_keys({kind, [key | _] = args}, at) when kind in ["Map", "Set"] do
    if variables(key) != [], do: fail(at, "E1006", "ambiguous key type, add an annotation")
    unless key?(key), do: fail(at, "E8001", "unstable or unsupported key type #{show(key)}")
    Enum.each(args, &check_keys(&1, at))
  end

  def check_keys({_, args}, at), do: Enum.each(args, &check_keys(&1, at))
  def check_keys(_, _), do: :ok

  def narrow(t, expected, node, s) do
    case s.table.refinements[expected] do
      {^t, lo, hi} ->
        n = measure(node)

        if is_nil(n) do
          t
        else
          if n < lo or n > hi,
            do: fail(node, "E2201", "literal outside #{expected} range #{lo}..=#{hi}")

          expected
        end

      _ ->
        t
    end
  end

  defp measure(%{
         kind: :unary,
         fields: %{
           op: %{text: "-"},
           value: %{kind: :literal, fields: %{token: %{kind: :int} = tok}}
         }
       }),
       do: -Ternlo.Literal.value(tok)

  defp measure(%{kind: :literal, fields: %{token: tok}}) do
    value = Ternlo.Literal.value(tok)
    if is_binary(value), do: length(String.to_charlist(value)), else: value
  end

  defp measure(_), do: nil
end
