defmodule Ternlo.ResolutionDifferential do
  @moduledoc "Run the bootstrap resolver on syntax facts, independently of the reference results."
  alias Ternlo.{Project, Node, Stdlib}
  alias Ternlo.Checker.{Imports, Symbols}

  @source Path.join(__DIR__, "semantic/resolution.ternlo")
  @runtime ~w(ternlo_db ternlo_web ternlo_debug ternlo_h2 ternlo_parallel ternlo_mature
    ternlo_mesh ternlo_json ternlo_client ternlo_decimal ternlo_persistent ternlo_discovery
    ternlo_rt ternlo_worker ternlo_resource ternlo_pg ternlo_remote ternlo_http ternlo_service)
  @types ~w(Remote RemoteClassifier Json Database HttpClient Int Byte Float Decimal Bool Unit
    Bytes String Result Option List Map Set Vector Secret Grants SupervisorGrant Output Deadline
    CallError ReadFile Packages ReadingRepo RemoteReadings ServiceError)
  @arities Map.merge(Map.new(@types, &{&1, 0}), %{
             "Result" => 2,
             "Map" => 2,
             "Option" => 1,
             "List" => 1,
             "Set" => 1,
             "Vector" => 1,
             "Remote" => 1,
             "Secret" => 1
           })

  def verify!(projects) do
    {:ok, entries} = Project.check(%{@source => File.read!(@source)})
    {:ok, artifacts} = Project.compile(entries)
    inputs = Enum.map(projects, &input/1)

    Ternlo.BootstrapLexer.with_frontend("ternlo", fn ->
      true = Ternlo.BootstrapLexer.frontend?()
      ^inputs = Enum.map(projects, &input/1)
    end)

    reserved = @runtime ++ Stdlib.modules() ++ Map.keys(Stdlib.sources())
    catalog = {:Catalog, reserved, @arities, Stdlib.operations(%{})}
    # The fixed atoms in the evaluator allow safe ETF decoding in a fresh VM.
    {out, status} =
      Ternlo.VM.execute(artifacts, {inputs, catalog}, """
      _ = {'Catalog','Source','Decl','Hint','Demand','Use','Site','Param','Value'},
      {Cases, Catalog} = Input,
      Run = fun({Sources, Keys}) -> 'bootstrap.resolution':analyze(Sources, Keys, Catalog) end,
      io:put_chars(base64:encode(term_to_binary(lists:map(Run, Cases)))),
      halt().
      """)

    if status != 0, do: raise(String.slice(out, 0, 700))
    outputs = :erlang.binary_to_term(Base.decode64!(out), [:safe])
    true = length(outputs) == length(projects)

    Enum.zip(projects, outputs)
    |> Enum.each(fn {files, result} ->
      expected = reference(files)
      actual = normalize(result)

      if expected != actual do
        mismatch =
          if is_list(expected) and is_list(actual) and length(expected) == length(actual) do
            Enum.zip(expected, actual) |> Enum.find(fn {a, b} -> a != b end)
          else
            {expected, actual}
          end

        raise "resolution mismatch for #{inspect(Map.keys(files))}: #{inspect(mismatch, limit: 300)}"
      end
    end)

    :ok
  end

  defp normalize({:Failure, {:Problem, path, {:Site, _, a, b}, code, message}}),
    do: {path, code, message, a, b}

  defp normalize({:Success, rows}) do
    Enum.map(rows, fn {:Resolved, path, keys, uses, sigs, order, exports} ->
      {path, Enum.sort(keys), uses, sigs, order, exports}
    end)
  end

  defp input(files) do
    sources = Enum.map(Enum.sort(files), &source(&1, false))

    deps =
      for {:Source, _, _, imports, _, _} <- sources, {:Demand, name, _, _, _} <- imports, do: name

    bundled = Stdlib.sources() |> Map.take(deps) |> Map.values() |> Enum.map(&source(&1, true))
    all = sources ++ bundled
    keys = for {:Source, _, {:Site, key, _, _}, _, _, _} <- all, do: key
    {all, Enum.sort(keys)}
  end

  defp source({path, text}, bundled) do
    {:ok, tree} = Ternlo.parse(text)
    {imports, items} = Enum.split_with(tree.fields.items, &(&1.kind == :import))

    demands =
      for %{fields: f} = i <- imports do
        {:Demand, path(f.name), (f.alias || List.last(f.name)).text, Enum.map(f.members, &site/1),
         site(i)}
      end

    {:Source, path, site(hd(tree.fields.name), path(tree.fields.name)), demands,
     Enum.map(items, &decl/1), bundled}
  end

  defp path(tokens), do: Enum.map_join(tokens, ".", & &1.text)
  defp site(nil), do: {:Site, "", 0, 0}
  defp site(t), do: site(t, Map.get(t, :text, ""))
  defp site(t, text), do: {:Site, text, t.start, t.stop}

  defp decl(%{kind: kind, fields: f} = item) do
    vars =
      case kind do
        :function -> f.generics
        k when k in [:record, :variants, :refinement] -> f.params
        _ -> []
      end

    labels = Enum.map(fields(item), &site(&1.fields.name))

    groups =
      case kind do
        :record -> Enum.map(f.fields, &hints(&1.fields.type))
        :variants -> Enum.map(f.variants, fn v -> Enum.flat_map(v.fields.payload, &hints/1) end)
        _ -> []
      end

    bounds = if kind == :refinement, do: [{f.base.text, f.measure.text, f.lo, f.hi}], else: []

    {types, offset} =
      case kind do
        :function ->
          args = Enum.flat_map(f.params, &hints(&1.fields.type))
          {args ++ hints(f.output) ++ optional(f.error), if(f.error, do: length(args), else: -1)}

        k when k in [:record, :variants] ->
          {List.flatten(groups), -1}

        :constant ->
          {hints(f.type), -1}

        _ ->
          {[], -1}
      end

    incomplete =
      kind == :function and (is_nil(f.output) or Enum.any?(f.params, &is_nil(&1.fields.type)))

    {:Decl, site(f.name), Atom.to_string(kind), f.public, Map.get(f, :opaque, false),
     Enum.map(vars, & &1.text), labels, types, uses(item), incomplete, offset,
     Map.get(f, :pure, false),
     if(kind == :variants, do: Enum.map(f.variants, &length(&1.fields.payload)), else: []),
     if(kind == :function, do: Enum.map(f.params, &param/1), else: []), value(Map.get(f, :value)),
     Enum.map(f.attributes, fn attr ->
       args =
         Enum.map(attr.fields.args, fn
           %{kind: :reference, fields: field} -> field.token.text
           _ -> ""
         end)

       {site(attr, attr.fields.name.text), args}
     end), Enum.map(groups, &length/1), site(item), bounds}
  end

  defp value(nil), do: {:Value, "", site(nil), site(nil)}

  defp value(%{kind: :member, fields: %{receiver: %{kind: :reference, fields: f}, name: field}}),
    do: {:Value, "member", site(field), site(f.token)}

  defp value(%{kind: :reference, fields: f}), do: {:Value, "reference", site(f.token), site(nil)}
  defp value(node), do: {:Value, Atom.to_string(node.kind), site(node), site(nil)}
  defp param(p), do: {:Param, site(p.fields.name), site(p), value(p.fields.default)}

  defp fields(%{kind: :record, fields: f}), do: f.fields
  defp fields(%{kind: :variants, fields: f}), do: f.variants
  defp fields(_), do: []
  defp optional(nil), do: []
  defp optional(t), do: hints(t)
  defp hints(nil), do: [{:Hint, {:Site, "_", 0, 0}, [], site(nil), 0}]

  defp hints(%{kind: :function_type, fields: f} = n) do
    kind = if f.pure, do: "pure fn", else: "fn"
    tag = if f.error, do: [{:Hint, site(n, "Result"), [], site(n), 2}], else: []

    [{:Hint, site(n, kind), [], site(n), length(f.args) + 1}] ++
      Enum.flat_map(f.args, &hints/1) ++ tag ++ hints(f.result) ++ optional(f.error)
  end

  defp hints(%{kind: :transition_type, fields: f} = n) do
    [
      {:Hint, site(n, "#transition"), [], site(n), length(f.types)}
      | Enum.flat_map(f.types, &hints/1)
    ]
  end

  defp hints(%{fields: f} = n) do
    [
      {:Hint, site(f.name), Enum.map(f.path, &site/1), site(n), length(f.args)}
      | Enum.flat_map(f.args, &hints/1)
    ]
  end

  defp uses(%Node{kind: :type, fields: f} = n) do
    prefix =
      case f.path do
        [] -> site(nil)
        [token] -> site(token)
        _ -> site(n, ".")
      end

    [{:Use, site(f.name), "type", prefix, "", site(nil)} | uses(f.args)]
  end

  defp uses(%Node{
         kind: :member,
         fields: %{receiver: %{kind: :reference, fields: f}, name: field}
       }) do
    mode = if field.kind == :type, do: "variant", else: "member"
    [{:Use, site(f.token), mode, site(nil), "", site(field)}]
  end

  defp uses(%Node{kind: :reference, fields: f}),
    do: [{:Use, site(f.token), "ref", site(nil), "", site(nil)}]

  defp uses(%Node{kind: k, fields: f}) when k in [:constructor, :record_pattern] do
    [
      {:Use, site(f.name), "ctor", site(f.alias), if(f.owner, do: f.owner.text, else: ""),
       site(nil)}
      | uses(f.args)
    ]
  end

  defp uses(%Node{fields: f}), do: uses(Map.values(f))
  defp uses(xs) when is_list(xs), do: Enum.flat_map(xs, &uses/1)
  defp uses(_), do: []

  defp reference(files) do
    case Project.check(files) do
      {:error, path, [d]} ->
        {path, d.code, d.message, d.start, d.stop}

      {:ok, entries} ->
        apis =
          Map.new(entries, fn e ->
            {Imports.name(e.checked.tree), Imports.interface(e.checked)}
          end)

        trees =
          Map.new(entries, fn e ->
            {:ok, raw} = Ternlo.parse(e.source)
            {e.path, raw}
          end)

        graph =
          Map.new(entries, fn e ->
            raw = trees[e.path]
            deps = for %{kind: :import, fields: f} <- raw.fields.items, do: Imports.path(f.name)
            {Imports.name(e.checked.tree), deps}
          end)

        for e <- entries do
          raw = trees[e.path]
          deps = for %{kind: :import, fields: f} <- raw.fields.items, do: Imports.path(f.name)
          {tree, external} = Imports.resolve(raw, Map.take(apis, closure(deps, graph, [])))
          items = tree.fields.items

          refs =
            for i <- items do
              for {:Use, {:Site, name, _, _}, _, _, _, _} <- uses(i), do: name
            end

          {expanded, ext, _} = Ternlo.Checker.Interfaces.expand(tree, external)
          table = Symbols.collect(ext ++ Ternlo.Actors.expand(expanded).fields.items)
          sigs = Enum.map(items, &signature(&1, table))

          # Only source declarations at this stage. Synthetic witnesses belong to #115.
          mod = Imports.name(raw)
          api = Enum.reject(apis[mod], &String.contains?(&1.fields.name.text, ".$impl$"))
          public = Symbols.collect(external ++ api)
          exported = Enum.map(api, &signature(&1, public))

          {e.path, Enum.sort(tree.fields.imported), refs, sigs,
           Enum.map(Symbols.order(items), & &1.fields.name.text), exported}
        end
    end
  end

  defp closure([], _, acc), do: acc

  defp closure([name | tail], graph, acc) do
    if name in acc,
      do: closure(tail, graph, acc),
      else: closure(Map.get(graph, name, []) ++ tail, graph, [name | acc])
  end

  defp signature(%{kind: k, fields: f}, t) do
    key = f.name.text

    labels =
      case k do
        :record -> t.layouts[key]
        :variants -> Enum.map(t.variants[key], &elem(&1, 0))
        _ -> []
      end

    types =
      case k do
        :function -> t.functions[key].args ++ [t.functions[key].result]
        :record -> Enum.map(t.layouts[key], &Map.fetch!(t.records[key], &1))
        :variants -> Enum.flat_map(t.variants[key], &elem(&1, 1))
        :constant -> [t.constants[key]]
        _ -> []
      end

    widths =
      if k == :variants, do: Enum.map(t.variants[key], fn {_, args} -> length(args) end), else: []

    params =
      if k == :function do
        for p <- t.functions[key].params do
          {p.fields.name.text, site(p.fields.default)}
        end
      else
        []
      end

    bounds =
      if k == :refinement do
        {base, lo, hi} = Map.fetch!(t.refinements, key)
        [{base, f.measure.text, lo, hi}]
      else
        []
      end

    {:Signature, key, Map.get(t.parameters, key, []), Enum.flat_map(types, &flatten/1), labels,
     k == :function and t.functions[key].pure, Atom.to_string(k), widths, params, bounds}
  end

  defp flatten({name, args}), do: [{name, length(args)} | Enum.flat_map(args, &flatten/1)]
  defp flatten(ref) when is_reference(ref), do: [{"_", 0}]
  defp flatten(name), do: [{name, 0}]
end
