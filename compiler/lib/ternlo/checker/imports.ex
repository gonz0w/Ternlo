defmodule Ternlo.Checker.Imports do
  @moduledoc "Resolve imports against already checked public interfaces. No runtime module lookup."
  import Ternlo.Checker.Types
  alias Ternlo.Node

  @std Ternlo.Stdlib.modules()
  def path(tokens), do: Enum.map_join(tokens, ".", & &1.text)
  def name(tree), do: path(tree.fields.name)

  def resolve(tree, interfaces) do
    {imports, items} = Enum.split_with(tree.fields.items, &(&1.kind == :import))
    locals = Map.new(items, &{&1.fields.name.text, true})

    {aliases, names, external} =
      Enum.reduce(imports, {%{}, %{}, %{}}, fn %{fields: f} = item, {aliases, names, ext} ->
        mod = path(f.name)

        api =
          case mod do
            lib when lib in @std -> []
            _ -> Map.get(interfaces, mod) || fail(item, "E4001", "missing module #{mod}")
          end

        ext = Map.put(ext, mod, api)

        if f.members == [] do
          key = (f.alias || List.last(f.name)).text

          if Map.has_key?(aliases, key) or Map.has_key?(locals, key) or Map.has_key?(names, key),
            do: fail(item, "E1002", "duplicate import #{key}")

          {Map.put(aliases, key, mod), names, ext}
        else
          names =
            Enum.reduce(f.members, names, fn token, acc ->
              key = token.text
              full = mod <> "." <> key

              if mod == "std.sql",
                do: Ternlo.SQL.signature(Map.get(tree.fields, :queries, %{}), key, token),
                else: if(mod in @std, do: Ternlo.Checker.Core.signature(full, token))

              if not Enum.any?(api, &(&1.fields.name.text == full)) and
                   mod not in @std,
                 do: fail(token, "E4002", "#{full} is not exported")

              if Map.has_key?(acc, key) or Map.has_key?(locals, key) or Map.has_key?(aliases, key),
                do: fail(token, "E1002", "duplicate import #{key}")

              Map.put(acc, key, full)
            end)

          {aliases, names, ext}
        end
      end)

    api = List.flatten(Map.values(Map.merge(interfaces, external)))

    variants =
      for %{kind: :variants, fields: f} <- items ++ api, v <- f.variants, into: %{} do
        {{f.name.text, List.last(String.split(v.fields.name.text, "."))}, v.fields.name.text}
      end

    items = Enum.map(items, &rewrite(&1, names, Map.put(aliases, :variants, variants)))

    layouts =
      for %{kind: :record, fields: f} <- items ++ api,
          into: %{},
          do: {f.name.text, Enum.map(f.fields, & &1.fields.name.text)}

    items = patterns(items, layouts)

    imported = MapSet.new(Map.keys(names) ++ Map.keys(aliases))

    %{tree | fields: Map.merge(tree.fields, %{items: items, imported: imported})}
    |> then(&{&1, api})
  end

  defp patterns(%Node{kind: :constructor, fields: f} = n, layouts) do
    case layouts[f.name.text] do
      nil ->
        if Enum.any?(f.args, &(&1.kind in [:field_pattern, :omit])),
          do: fail(n, "E1003", "expected a visible record")

        put_in(n.fields.args, patterns(f.args, layouts))

      layout ->
        {fields, tail} = Enum.split_while(f.args, &(&1.kind == :field_pattern))

        unless tail == [] or match?([%{kind: :omit}], tail),
          do: fail(n, "E1003", "record patterns require named fields and optional final ..")

        named = Map.new(fields, &{&1.fields.name.text, &1.fields.value})

        if map_size(named) != length(fields) or Map.keys(named) -- layout != [] or
             (tail == [] and map_size(named) != length(layout)),
           do: fail(n, "E1003", "unknown, duplicate or missing field in record pattern")

        args =
          Enum.map(layout, fn label ->
            named[label] || %{hd(tail) | kind: :wildcard, fields: %{omitted: true}}
          end)

        %{n | kind: :record_pattern, fields: %{f | args: patterns(args, layouts)}}
    end
  end

  defp patterns(%Node{} = n, l),
    do: %{n | fields: Map.new(n.fields, fn {k, v} -> {k, patterns(v, l)} end)}

  defp patterns(xs, l) when is_list(xs), do: Enum.map(xs, &patterns(&1, l))
  defp patterns(x, _), do: x

  # Only signatures are imported. Defaults are frozen in the defining module.
  def interface(checked) do
    mod = name(checked.tree)
    items = Enum.filter(checked.tree.fields.items, & &1.fields.public)

    names =
      Map.new(items, fn item ->
        n = item.fields.name.text
        {n, mod <> "." <> n}
      end)

    Enum.map(items, fn item ->
      f = item.fields

      fields =
        case item.kind do
          :persistent ->
            %{f | initial: nil, body: nil}

          :actor ->
            %{
              f
              | type: nil,
                initial: nil,
                handlers: Enum.map(f.handlers, &put_in(&1.fields.body, nil))
            }

          :function ->
            params = checked.functions[f.name.text].params
            %{f | body: nil, params: params}

          :variants ->
            %{
              f
              | variants:
                  Enum.map(f.variants, fn v ->
                    put_in(v.fields.name.text, mod <> "." <> v.fields.name.text)
                  end)
            }

          _ ->
            f
        end

      fields = %{fields | name: %{f.name | text: names[f.name.text]}}

      if Map.get(f, :opaque, false) do
        %{
          item
          | kind: :opaque,
            fields: %{name: fields.name, public: true, attributes: [], params: f.params}
        }
      else
        rewrite(%{item | fields: fields}, names, %{})
      end
    end)
  end

  defp rewrite(%Node{kind: :member} = n, names, aliases) do
    n = descend(n, names, aliases)
    field = n.fields.name

    case n.fields.receiver do
      %{kind: :reference, fields: %{token: tok}} ->
        key =
          cond do
            aliases[tok.text] -> aliases[tok.text] <> "." <> field.text
            field.kind == :type -> variant(aliases, tok.text, field)
            true -> nil
          end

        if key, do: %{n | kind: :reference, fields: %{token: %{field | text: key}}}, else: n

      _ ->
        n
    end
  end

  defp rewrite(%Node{kind: :constructor, fields: f} = n, names, aliases) do
    key =
      cond do
        f.alias && f.owner -> variant(aliases, qualified(aliases, f.alias, f.owner), f.name)
        f.alias -> qualified(aliases, f.alias, f.name)
        f.owner -> variant(aliases, Map.get(names, f.owner.text, f.owner.text), f.name)
        true -> f.name.text
      end

    descend(put_in(n.fields.name.text, key), names, aliases)
  end

  defp rewrite(%Node{kind: :reference, fields: f} = n, names, _) do
    put_in(n.fields.token.text, Map.get(names, f.token.text, f.token.text))
  end

  defp rewrite(%Node{kind: :type, fields: f} = n, names, aliases) do
    key =
      case f.path do
        [] ->
          Map.get(names, f.name.text, f.name.text)

        [token] ->
          (aliases[token.text] || fail(token, "E4001", "unknown module alias")) <>
            "." <> f.name.text

        _ ->
          fail(n, "E4001", "use a module alias")
      end

    descend(%{n | fields: %{f | path: [], name: %{f.name | text: key}}}, names, aliases)
  end

  defp rewrite(%Node{} = n, names, aliases), do: descend(n, names, aliases)

  defp rewrite(list, names, aliases) when is_list(list),
    do: Enum.map(list, &rewrite(&1, names, aliases))

  defp rewrite(v, _, _), do: v

  defp qualified(aliases, token, name),
    do: (aliases[token.text] || fail(token, "E4001", "unknown module alias")) <> "." <> name.text

  defp variant(_, "ServiceError", token), do: "ServiceError." <> token.text
  defp variant(_, "CallError", token), do: "CallError." <> token.text

  defp variant(aliases, type, token),
    do: aliases.variants[{type, token.text}] || fail(token, "E1004", "unknown variant on #{type}")

  defp descend(n, names, aliases),
    do: %{n | fields: Map.new(n.fields, fn {k, v} -> {k, rewrite(v, names, aliases)} end)}
end
