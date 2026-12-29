defmodule Ternlo.Checker.Types do
  @moduledoc false
  # Variables are fresh references. Ordinary type names are source binaries,
  # and applied types are {name, arguments}. Never intern source identifiers.
  def resolve(t, subs) when is_reference(t) do
    case Map.fetch(subs, t) do
      :error -> t
      {:ok, v} -> resolve(v, subs)
    end
  end

  def resolve({name, args}, subs), do: {name, Enum.map(args, &resolve(&1, subs))}
  def resolve(t, _), do: t

  def variables({_, args}), do: Enum.flat_map(args, &variables/1)
  def variables(t) when is_reference(t), do: [t]
  def variables(_), do: []

  def base({name, _}), do: name
  def base(t), do: t
  def replace({n, args}, bindings), do: {n, Enum.map(args, &replace(&1, bindings))}
  def replace(t, bindings), do: Map.get(bindings, t, t)
  def slots(table, name), do: Map.get(table.parameters, name, [])

  def specialize(table, {name, args}, types) do
    replacements = Map.new(Enum.zip(slots(table, name), args))
    Enum.map(types, &replace(&1, replacements))
  end

  def specialize(_, _, types), do: types

  def instantiate(types, params) do
    replacements = Map.new(params, &{&1, make_ref()})
    Enum.map(types, &replace(&1, replacements)) |> freshen()
  end

  def freshen(types) do
    replacements = for v <- Enum.flat_map(types, &variables/1), into: %{}, do: {v, make_ref()}
    Enum.map(types, &resolve(&1, replacements))
  end

  def show({"#tuple", args}), do: "(" <> Enum.map_join(args, ", ", &show/1) <> ")"
  def show("$" <> name), do: name

  def show({kind, args}) when kind in ["fn", "pure fn"] do
    {params, [result]} = Enum.split(args, -1)
    kind <> "(" <> Enum.map_join(params, ", ", &show/1) <> ") -> " <> show(result)
  end

  def show({name, args}), do: name <> "<" <> Enum.map_join(args, ", ", &show/1) <> ">"
  def show(t) when is_reference(t), do: "?"
  def show(t), do: t

  def unify(s, a, b, at) do
    left = resolve(a, s.subs)
    right = resolve(b, s.subs)

    case {left, right} do
      {t, t} ->
        s

      {v, t} when is_reference(v) ->
        bind(s, v, t, at)

      {t, v} when is_reference(v) ->
        bind(s, v, t, at)

      {{n, xs}, {n, ys}} when length(xs) == length(ys) ->
        Enum.zip(xs, ys) |> Enum.reduce(s, fn {x, y}, acc -> unify(acc, x, y, at) end)

      _ ->
        fail(at, "E1001", "expected #{show(left)}, received #{show(right)}")
    end
  end

  defp bind(s, v, t, at) do
    if v in variables(t), do: fail(at, "E1001", "infinite type")
    %{s | subs: Map.put(s.subs, v, t)}
  end

  def fail(at, code, message), do: throw({:semantic, at, code, message})
end
