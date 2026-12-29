defmodule Ternlo.Checker.Symbols do
  @moduledoc false
  import Ternlo.Checker.Types

  @builtins ~w(Remote RemoteClassifier Json Database HttpClient Int Byte Float Decimal Bool Unit Bytes String Result Option List Map Set Vector Secret Grants SupervisorGrant Output Deadline CallError ReadFile Packages ReadingRepo RemoteReadings ServiceError)
  def collect(items) do
    declarations =
      Enum.reduce(items, %{}, fn item, table ->
        f = item.fields

        Enum.each(f.attributes, fn attr ->
          case {attr.fields.name.text, item.kind, attr.fields.args} do
            {"test", :function, []} ->
              if f.params != [] or f.public or f.generics != [] or length(f.attributes) != 1,
                do: fail(attr, "E4101", "tests must be private and parameterless")

            {"derive", k, [%{kind: :reference, fields: %{token: %{text: "Equal"}}}]}
            when k in [:record, :variants] ->
              :ok

            _ ->
              fail(attr, "E1005", "unsupported attribute")
          end
        end)

        name = f.name.text

        if name in ["Sendable", "Self"] or name in @builtins or Map.has_key?(table, name),
          do: duplicate(f.name)

        Map.put(table, name, item)
      end)

    types =
      for {n, d} <- declarations,
          d.kind in [:record, :variants, :refinement, :actor, :supervisor, :opaque],
          do: n

    parameters =
      Map.new(items, fn item ->
        f = item.fields

        vars =
          case item.kind do
            :function -> f.generics
            k when k in [:record, :variants, :refinement, :opaque] -> f.params
            _ -> []
          end

        names = Enum.map(vars, & &1.text)

        if Enum.uniq(names) != names or Enum.any?(names, &(&1 in types or &1 in @builtins)),
          do: duplicate(f.name)

        {f.name.text, Enum.map(names, &("$" <> &1))}
      end)

    base = %{
      actor_names: for({n, %{kind: :actor}} <- declarations, do: n),
      parameters: parameters,
      vars: [],
      refinements: %{"Byte" => {"Int", 0, 255}},
      literals: Map.new(for %{kind: :constant, fields: f} <- items, do: {f.name.text, f.value}),
      layouts:
        Map.new(
          for %{kind: :record, fields: f} <- items,
              do: {f.name.text, Enum.map(f.fields, & &1.fields.name.text)}
        ),
      equal:
        MapSet.new(
          for %{kind: k, fields: f} <- items,
              k in [:record, :variants],
              f.attributes != [],
              do: f.name.text
        ),
      names: MapSet.new(@builtins ++ types),
      records: %{},
      variants: %{},
      ctors: %{},
      functions: %{},
      constants: %{}
    }

    a = make_ref()
    b = make_ref()

    base =
      base
      |> add_enum({"Result", [a, b]}, [{"Ok", [a]}, {"Err", [b]}])
      |> add_enum(
        "CallError",
        Enum.map(
          ~w(Unavailable Overloaded TimedOut Denied InvalidPolicy),
          &{"CallError." <> &1, []}
        )
      )
      |> add_enum(
        "ServiceError",
        Enum.map(
          ~w(Unavailable TimedOut Denied InvalidRequest OutcomeUnknown Overloaded),
          &{"ServiceError." <> &1, []}
        )
      )
      |> add_enum("Json", [
        {"JNull", []},
        {"JBool", ["Bool"]},
        {"JInt", ["Int"]},
        {"JFloat", ["Float"]},
        {"JString", ["String"]},
        {"JArray", [{"List", ["Json"]}]},
        {"JObject", [{"Map", ["String", "Json"]}]}
      ])
      |> add_enum({"Option", [a]}, [{"Some", [a]}, {"None", []}])

    table =
      Enum.reduce(items, base, fn item, table ->
        %{register(item, %{table | vars: table.parameters[item.fields.name.text]}) | vars: []}
      end)

    Enum.each(items, fn d ->
      if Map.has_key?(table.ctors, d.fields.name.text), do: duplicate(d.fields.name)

      if Map.get(d.fields, :opaque, false) and
           Ternlo.Checker.Obligations.contains_result?(d.fields.name.text, table),
         do: fail(d, "E3001", "opaque type cannot hide unhandled Results")

      if d.fields.public and not Map.get(d.fields, :opaque, false),
        do: public_surface(d, declarations)
    end)

    table
  end

  defp public_surface(%{kind: kind, fields: f}, declarations) do
    exposed =
      case kind do
        k when k in [:interface, :opaque] ->
          []

        :function ->
          [f.output, f.error | Enum.map(f.params, & &1.fields.type)] ++
            Map.get(f, :contracts, []) ++ [Map.get(f, :contract)]

        :record ->
          Enum.map(f.fields, & &1.fields.type)

        :variants ->
          Enum.flat_map(f.variants, & &1.fields.payload)

        :constant ->
          [f.type]

        :persistent ->
          [f.type, f.payload]

        :actor ->
          Enum.flat_map(f.handlers, fn h ->
            [h.fields.output | Enum.map(h.fields.params, & &1.fields.type)]
          end)

        :supervisor ->
          Enum.map(f.children, & &1.fields.type)

        :refinement ->
          []
      end

    Enum.each(exposed, &visible_type(&1, declarations))
  end

  defp visible_type(nil, _), do: :ok

  defp visible_type(%{kind: :function_type, fields: f}, decls),
    do: Enum.each([f.result, f.error | f.args], &visible_type(&1, decls))

  defp visible_type(%{fields: f}, declarations) do
    case declarations[f.name.text] do
      %{fields: %{public: false}} ->
        fail(f.name, "E1007", "public declaration exposes private type '#{f.name.text}'")

      _ ->
        Enum.each(f.args, &visible_type(&1, declarations))
    end
  end

  defp register(item, table) do
    f = item.fields
    name = f.name.text

    case item.kind do
      k when k in [:persistent, :actor, :supervisor, :interface, :opaque] ->
        table

      :record ->
        fields =
          Enum.reduce(f.fields, %{}, fn %{fields: field}, acc ->
            if Map.has_key?(acc, field.name.text), do: duplicate(field.name)
            Map.put(acc, field.name.text, type(table, field.type))
          end)

        put_in(table, [:records, name], fields)

      :variants ->
        {entries, _} =
          Enum.map_reduce(f.variants, table.ctors, fn %{fields: v}, seen ->
            key = v.name.text
            if Map.has_key?(seen, key) or MapSet.member?(table.names, key), do: duplicate(v.name)
            {{key, Enum.map(v.payload, &type(table, &1))}, Map.put(seen, key, true)}
          end)

        add_enum(table, if(table.vars == [], do: name, else: {name, table.vars}), entries)

      :refinement ->
        unless {f.base.text, f.measure.text} in [{"Int", "value"}, {"String", "length"}] and
                 f.lo <= f.hi and f.params == [] and (f.base.text == "Int" or f.lo >= 0),
               do: fail(item, "E2201", "invalid refinement interval or base")

        put_in(table, [:refinements, name], {f.base.text, f.lo, f.hi})

      :function ->
        if f.public and incomplete?(f),
          do: fail(f.name, "E1003", "public functions require a complete signature")

        args = Enum.map(f.params, &type(table, &1.fields.type))
        output = type(table, f.output)
        result = if f.error, do: {"Result", [output, type(table, f.error)]}, else: output

        put_in(table, [:functions, name], %{
          args: args,
          result: result,
          pure: f.pure,
          test: f.attributes != [],
          generic: table.vars,
          bounds: Map.get(f, :bounds, []),
          witnesses: [],
          virtual: Map.get(f, :virtual, false),
          params: defaults(f.params, table)
        })

      :constant ->
        put_in(table, [:constants, name], type(table, f.type))
    end
  end

  defp defaults(params, table) do
    {result, _} =
      Enum.map_reduce(params, false, fn p, optional ->
        default = p.fields.default

        if optional and is_nil(default),
          do: fail(p, "E1003", "required parameter follows a default")

        default =
          case default do
            nil ->
              nil

            %{kind: :reference, fields: %{token: t}} ->
              table.literals[t.text] || fail(t, "E2002", "default requires a constant")

            v ->
              v
          end

        if default && default.kind not in [:literal, :unit],
          do: fail(default, "E2002", "default requires a literal constant")

        {put_in(p.fields.default, default), not is_nil(default)}
      end)

    result
  end

  def incomplete?(f), do: is_nil(f.output) or Enum.any?(f.params, &is_nil(&1.fields.type))

  defp add_enum(table, result, entries) do
    name =
      case result do
        {n, _} -> n
        n -> n
      end

    ctors =
      Enum.reduce(entries, table.ctors, fn {key, args}, cs ->
        Map.put(cs, key, [result | args])
      end)

    %{table | variants: Map.put(table.variants, name, entries), ctors: ctors}
  end

  def duplicate(tok), do: fail(tok, "E1002", "duplicate declaration or binding '#{tok.text}'")

  def type(table, %{fields: %{name: %{text: "#tuple"}, args: args}}),
    do: {"#tuple", Enum.map(args, &type(table, &1))}

  def type(_, nil), do: make_ref()

  def type(table, %{kind: :transition_type, fields: f}),
    do: {"#transition", Enum.map(f.types, &type(table, &1))}

  def type(table, %{kind: :function_type, fields: f}) do
    result = type(table, f.result)
    out = if f.error, do: {"Result", [result, type(table, f.error)]}, else: result
    {if(f.pure, do: "pure fn", else: "fn"), Enum.map(f.args, &type(table, &1)) ++ [out]}
  end

  def type(table, %{fields: f} = node) do
    name = f.name.text

    if f.path != [] or (not MapSet.member?(table.names, name) and ("$" <> name) not in table.vars),
      do: fail(node, "E1004", "unknown type '#{name}'")

    arity =
      Map.get(
        %{
          "Result" => 2,
          "Option" => 1,
          "List" => 1,
          "Map" => 2,
          "Set" => 1,
          "Vector" => 1,
          "Remote" => 1,
          "Secret" => 1
        },
        name,
        length(slots(table, name))
      )

    name = if ("$" <> name) in table.vars, do: "$" <> name, else: name
    if length(f.args) != arity, do: fail(node, "E1003", "#{name} expects #{arity} type arguments")
    result = if arity == 0, do: name, else: {name, Enum.map(f.args, &type(table, &1))}

    if name == "Remote" and hd(elem(result, 1)) not in table.actor_names,
      do: fail(node, "E5002", "Remote requires a declared actor protocol")

    if name in ["Map", "Set"], do: Ternlo.Checker.Core.check_keys(result, node)
    result
  end

  # Dependencies first, so completed private signatures can be instantiated
  # independently. Cycles may use only fully declared signatures.
  def order(items) do
    bodies =
      for %{kind: kind, fields: f} = item <- items,
          kind in [:function, :constant],
          into: %{},
          do: {f.name.text, item}

    {_, reverse} =
      Enum.reduce(items, {MapSet.new(), []}, fn item, acc ->
        visit(item.fields.name.text, bodies, [], acc)
      end)

    Enum.reverse(reverse)
  end

  defp visit(name, bodies, path, {done, _acc} = state) do
    cond do
      not Map.has_key?(bodies, name) or MapSet.member?(done, name) ->
        state

      name in path ->
        cycle = [name | Enum.take_while(path, &(&1 != name))]

        Enum.each(cycle, fn key ->
          d = bodies[key]

          if d.kind == :constant or incomplete?(d.fields),
            do: fail(d.fields.name, "E1003", "constant cycle or missing recursive signature")
        end)

        state

      true ->
        item = bodies[name]

        {done, acc} =
          Enum.reduce(references(item), state, fn key, st ->
            visit(key, bodies, [name | path], st)
          end)

        {MapSet.put(done, name), [item | acc]}
    end
  end

  # The compiler binds all adapter operands locally. None refer to globals.
  defp references(%{kind: :runtime, fields: %{op: op}})
       when op in [:recover, :recover_trace, :snapshot], do: []

  defp references(%{kind: :reference, fields: f}), do: [f.token.text]
  defp references(%{fields: fields}), do: Enum.flat_map(Map.values(fields), &references/1)
  defp references(xs) when is_list(xs), do: Enum.flat_map(xs, &references/1)
  defp references(_), do: []
end
