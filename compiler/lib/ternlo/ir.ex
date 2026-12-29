defmodule Ternlo.IR do
  @moduledoc """
  Typed, structured IR. All expression and pattern instructions carry a source
  range. Locals identify their binding by byte offset, never by spelling.
  """
  alias Ternlo.Checker.{Defaults, Types}

  defmodule Op do
    @enforce_keys [:op, :type, :span, :line, :args]
    defstruct @enforce_keys
  end

  defstruct [:name, :records, :functions, :variants, :public_types]

  def lower(checked, source) do
    %{name: path, items: items} = checked.tree.fields
    name = Enum.map_join(path, ".", & &1.text)
    if byte_size(name) > 240, do: reject(hd(path), "module name exceeds 240 bytes")
    if length(items) > 2048, do: reject(hd(path), "too many declarations for one BEAM module")

    for %{kind: kind, fields: f} <- items do
      if byte_size(f.name.text) > 240, do: reject(f.name, "name exceeds 240 bytes")

      if kind == :variants do
        for variant <- f.variants do
          if byte_size(variant.fields.name.text) > 240,
            do: reject(variant.fields.name, "variant name exceeds 240 bytes")
        end
      end
    end

    records =
      for %{kind: :record, fields: f} <- items,
          into: %{},
          do: {f.name.text, Enum.map(f.fields, & &1.fields.name.text)}

    variants =
      for %{kind: :variants, fields: f} <- items,
          into: %{},
          do: {f.name.text, Enum.map(f.variants, & &1.fields.name.text)}

    lines =
      [0 | Enum.map(:binary.matches(source, "\n"), fn {i, 1} -> i + 1 end)] |> List.to_tuple()

    ctx = %{
      types: checked.types,
      table: checked.table,
      dispatch: checked.table.dispatch,
      signatures: checked.functions,
      records:
        Map.put(checked.table.layouts, "Grants", ["supervisor", "output", "input", "packages"]),
      trees: checked.table.trees,
      refinements: checked.table.refinements,
      constants: Map.new(checked.table.literals, fn {k, v} -> {k, constant(v)} end),
      lines: lines,
      env: %{}
    }

    functions =
      for %{kind: :function, fields: f} <- items do
        if f.name.text == "module_info" or length(f.params) > 255,
          do: reject(f.name, "reserved function name or BEAM name/arity limit exceeded")

        sig = checked.functions[f.name.text]
        params = Enum.zip_with(f.params, sig.args, fn p, type -> binding(p.fields.name, type) end)

        hidden =
          Enum.with_index(sig.witnesses, fn _, i ->
            binding(%{f.name | text: "$method#{i}"}, "#method")
            |> put_in([Access.key(:args), :id], "Method#{i}")
          end)

        if length(params) + length(hidden) > 255,
          do: reject(f.name, "too many interface witnesses")

        ctx = %{ctx | env: Map.new(params, fn p -> {p.args.name, p.args.id} end)}
        body = lower_expr(f.body, ctx, is_nil(f.error))
        body = if f.error, do: op(f.body, ctx, :success, sig.result, body), else: body

        %{
          name: f.name.text,
          public: f.public,
          bounds: sig.bounds,
          witnesses: sig.witnesses,
          callback: Map.get(f, :callback, false),
          test: f.attributes != [],
          optional: for(p <- sig.params, p.fields.default != nil, do: p.fields.name.text),
          pure: f.pure,
          result: sig.result,
          params: params ++ hidden,
          body: body,
          line: f.name.line,
          fallible: not is_nil(f.error)
        }
      end

    public_types =
      for %{kind: kind, fields: %{public: true} = f} <- items,
          kind in [:record, :variants, :refinement, :persistent, :actor, :supervisor, :interface] do
        case if(Map.get(f, :opaque, false), do: :opaque, else: kind) do
          :opaque ->
            %{name: f.name.text, opaque: true}

          :interface ->
            %{
              name: f.name.text,
              parameters: Enum.map(f.params, & &1.text),
              methods:
                Enum.map(f.methods, fn %{fields: m} ->
                  %{
                    name: m.name.text,
                    pure: m.pure,
                    params: Enum.map(m.params, &type_name(&1.fields.type)),
                    returns: type_name(m.output),
                    error: if(m.error, do: type_name(m.error))
                  }
                end)
            }

          :persistent ->
            %{
              name: f.name.text,
              persistent: %{
                state: type_name(f.type),
                event: type_name(f.payload),
                snapshot_every: Ternlo.Literal.value(f.interval)
              }
            }

          :actor ->
            messages =
              for %{fields: h} <- f.handlers do
                %{
                  name: h.name.text,
                  mode: if(h.output, do: "ask", else: "on"),
                  params: Enum.map(h.params, &type_name(&1.fields.type)),
                  reply: if(h.output, do: type_name(h.output))
                }
              end

            %{name: f.name.text, messages: messages}

          :supervisor ->
            {children, {{strategy, max, period, capacity, shutdown}, _}} =
              checked.table.trees[f.name.text]

            %{
              name: f.name.text,
              strategy: Atom.to_string(strategy),
              max_restarts: max,
              within_seconds: period,
              capacity: capacity,
              shutdown_ms: shutdown,
              children:
                Enum.map(f.children, fn c ->
                  id = c.fields.name.text
                  %{name: id, actor: children[id]}
                end)
            }

          :refinement ->
            %{name: f.name.text, base: f.base.text, measure: f.measure.text, min: f.lo, max: f.hi}

          :record ->
            %{
              name: f.name.text,
              fields:
                Enum.map(f.fields, fn %{fields: field} ->
                  %{name: field.name.text, type: type_name(field.type)}
                end)
            }

          :variants ->
            %{
              name: f.name.text,
              variants:
                Enum.map(f.variants, fn %{fields: v} ->
                  %{name: v.name.text, payload: Enum.map(v.payload, &type_name/1)}
                end)
            }
        end
      end

    {:ok,
     %__MODULE__{
       name: name,
       records: records,
       variants: variants,
       functions: functions,
       public_types: public_types
     }}
  catch
    {:lower, at, msg} ->
      lines = :binary.split(binary_part(source, 0, at.start), "\n", [:global])

      loc = %{
        start: at.start,
        stop: at.stop,
        line: length(lines),
        column: length(String.to_charlist(List.last(lines))) + 1
      }

      {:error, [Ternlo.Diagnostic.new(loc, "B1001", msg)]}
  end

  defp type_name(%{kind: :function_type, fields: f}) do
    kind = if f.pure, do: "pure fn", else: "fn"

    kind <>
      "(" <>
      Enum.map_join(f.args, ", ", &type_name/1) <>
      ") -> " <> type_name(f.result) <> if(f.error, do: " ! " <> type_name(f.error), else: "")
  end

  defp type_name(%{fields: %{name: %{text: "#tuple"}, args: xs}}),
    do: "(" <> Enum.map_join(xs, ", ", &type_name/1) <> ")"

  defp type_name(%{fields: %{name: name, args: []}}), do: name.text

  defp type_name(%{fields: f}),
    do: f.name.text <> "<" <> Enum.map_join(f.args, ", ", &type_name/1) <> ">"

  defp reject(at, msg), do: throw({:lower, at, msg})

  defp line(lines, pos, lo, hi) when lo < hi do
    mid = div(lo + hi + 1, 2)
    if elem(lines, mid) <= pos, do: line(lines, pos, mid, hi), else: line(lines, pos, lo, mid - 1)
  end

  defp line(_, _, lo, _), do: lo + 1

  defp op(n, c, kind, type, args) do
    %Op{
      op: kind,
      type: type,
      args: args,
      span: {n.start, n.stop},
      line: line(c.lines, n.start, 0, tuple_size(c.lines) - 1)
    }
  end

  defp type(n, c), do: Map.fetch!(c.types, {n.start, n.stop})

  defp binding(t, type),
    do: %Op{
      op: :local,
      type: type,
      args: %{id: t.start, name: t.text},
      span: {t.start, t.stop},
      line: t.line
    }

  defp lower_expr(n, c, tail \\ false) do
    f = n.fields
    t = type(n, c)

    {kind, args} =
      case n.kind do
        :unit ->
          {:literal, :unit}

        :literal ->
          {:literal, literal(f.token)}

        :bytes ->
          {:literal, for(i <- f.items, into: <<>>, do: <<literal(i.fields.token)>>)}

        :reference ->
          name = f.token.text

          cond do
            Map.has_key?(c.env, name) ->
              {:local, %{id: c.env[name], name: name}}

            Map.has_key?(c.constants, name) ->
              {:literal, c.constants[name]}

            Map.has_key?(c.signatures, name) ->
              sig = c.signatures[name]
              hidden = witnesses(f.token, c)

              cond do
                sig.virtual ->
                  ref = hd(hidden)
                  {ref.op, ref.args}

                hidden == [] ->
                  {:function_ref, {name, length(sig.args)}}

                true ->
                  params =
                    Enum.with_index(Enum.drop(elem(t, 1), -1), fn ty, i ->
                      op(n, c, :local, ty, %{id: "Param#{n.start}_#{i}", name: nil})
                    end)

                  {:lambda,
                   {params,
                    op(n, c, :call, List.last(elem(t, 1)), {name, params ++ hidden, true})}}
              end

            true ->
              {:variant, {name, []}}
          end

        :using ->
          grant = lower_expr(f.acquire.fields.value.fields.target.fields.receiver, c)
          {lease, scope} = bind(c, f.name, "#lease")
          {:using, {grant, lease, lower_expr(f.body, scope, false)}}

        :runtime ->
          key = if f.op == :start, do: elem(c.trees[f.key], 1), else: f.key
          args = Enum.map(f.args, &lower_expr(&1, c))

          op =
            case {f.op, args} do
              {:ask, [%{type: "RemoteClassifier"} | _]} -> :remote_ask
              {:ask, [%{type: {"Remote", _}} | _]} -> :peer_ask
              {:send, [%{type: {"Remote", _}} | _]} -> :peer_send
              _ -> f.op
            end

          {:runtime, {{op, key}, args}}

        kind when kind in [:list, :cons, :map, :set, :tuple] ->
          {kind, Enum.map(f.items, &lower_expr(&1, c))}

        :loop ->
          {pat, scope} = pattern(f.pattern, c)
          {:loop, {pat, lower_expr(f.source, c), lower_expr(f.body, scope)}}

        k when k in [:break, :continue] ->
          {k, []}

        :interpolate ->
          {:interpolate,
           Enum.map(f.parts, fn
             str when is_binary(str) -> op(n, c, :literal, "String", str)
             part -> lower_expr(part, c)
           end)}

        :comprehension ->
          {pat, scope} = pattern(f.pattern, c)
          guard = if f.guard, do: lower_expr(f.guard, scope)
          {:comprehension, {pat, lower_expr(f.source, c), guard, lower_expr(f.body, scope)}}

        :lambda ->
          {_, types} = t

          {params, scope} =
            Enum.map_reduce(Enum.zip(f.params, types), c, fn {token, ty}, acc ->
              bind(acc, token, ty)
            end)

          {:lambda, {params, lower_expr(f.body, scope, true)}}

        :projection ->
          {_, [owner, field]} = t
          param = binding(f.name, owner)
          index = Enum.find_index(c.records[Types.base(owner)], &(&1 == f.name.text))
          {:lambda, {[param], op(n, c, :field, field, {param, index + 2})}}

        :group ->
          {:block, [lower_expr(hd(f.items), c, tail)]}

        :block ->
          last = length(f.items) - 1

          {ops, _} =
            Enum.map_reduce(Enum.with_index(f.items), c, fn
              {%{kind: :let, fields: let} = item, _}, scope ->
                value = lower_expr(let.value, scope)
                {pat, next} = pattern(let.pattern, scope)
                {op(item, scope, :bind, "Unit", {pat, value}), next}

              {item, i}, scope ->
                {lower_expr(item, scope, tail and last == i), scope}
            end)

          {:block, ops}

        :unary ->
          value = lower_expr(f.value, c)

          if value.type == "Decimal",
            do: {:builtin, {"std.decimal.neg", [value]}},
            else: {:unary, {f.op.text, value}}

        :binary_op ->
          left = lower_expr(f.left, c)
          right = lower_expr(f.right, c)
          operator = f.op.text

          cond do
            operator in ["+", "-", "*"] and left.type == "Int" and right.type == "Int" and
              left.op == :literal and right.op == :literal and abs(left.args) < 2_147_483_648 and
                abs(right.args) < 2_147_483_648 ->
              {:literal,
               case operator do
                 "+" -> left.args + right.args
                 "-" -> left.args - right.args
                 "*" -> left.args * right.args
               end}

            operator in ["==", "!="] and left.type != "Float" and
                numeric_equality?(left.type, c.table, []) ->
              {:builtin, {"std.decimal." <> operator, [left, right]}}

            left.type == "Decimal" ->
              {:builtin, {"std.decimal." <> operator, [left, right]}}

            true ->
              {:operator, {operator, left, right}}
          end

        :if ->
          no = if f.else, do: lower_expr(f.else, c, tail), else: op(n, c, :literal, "Unit", :unit)
          {:branch, {lower_expr(f.condition, c), lower_expr(f.then, c, tail), no}}

        :propagate ->
          {:propagate, lower_expr(f.value, c)}

        :match ->
          arms =
            Enum.map(f.arms, fn %{fields: arm} ->
              {pat, scope} = pattern(arm.pattern, c)
              guard = if arm.guard, do: lower_expr(arm.guard, scope)

              guard =
                if arm.pattern.kind == :interval do
                  p = arm.pattern
                  lo = op(p, c, :literal, "Int", p.fields.lo)
                  hi = op(p, c, :literal, "Int", p.fields.hi)
                  left = op(p, c, :operator, "Bool", {"<=", lo, pat})
                  right = op(p, c, :operator, "Bool", {"<=", pat, hi})
                  within = op(p, c, :operator, "Bool", {"&&", left, right})
                  if guard, do: op(p, c, :operator, "Bool", {"&&", within, guard}), else: within
                else
                  guard
                end

              {pat, guard, lower_expr(arm.body, scope, tail)}
            end)

          {:match, {lower_expr(f.value, c), arms}}

        :member ->
          receiver = lower_expr(f.receiver, c)
          index = Enum.find_index(c.records[Types.base(receiver.type)], &(&1 == f.name.text))
          {:field, {receiver, index + 2}}

        k when k in [:call, :pipeline] ->
          name = if f.target.kind == :reference, do: f.target.fields.token.text
          args = if k == :pipeline, do: [f.input | f.args], else: f.args

          cond do
            f.target.kind == :member and f.target.fields.name.text == "parse" ->
              key = f.target.fields.receiver.fields.token.text
              {:parse, {lower_expr(hd(args), c), c.refinements[key]}}

            f.target.kind == :member and f.target.fields.name.text == "value" ->
              {:block, [lower_expr(f.target.fields.receiver, c)]}

            is_nil(name) or Map.has_key?(c.env, name) ->
              {:invoke, [lower_expr(f.target, c) | Enum.map(args, &lower_expr(&1, c))]}

            Ternlo.Checker.Core.library?(name) ->
              values = Enum.map(args, &lower_expr(&1, c))

              name =
                if name == "std.assert.equal" and numeric_equality?(hd(values).type, c.table, []),
                  do: "std.decimal.assert",
                  else: name

              {:builtin, {name, values}}

            Map.has_key?(c.records, name) ->
              # Keep source evaluation order separate from physical field order.
              fields =
                Enum.map(args, fn arg ->
                  {arg.fields.name.text, lower_expr(arg.fields.value, c)}
                end)

              {:record, {name, fields, c.records[name]}}

            Map.has_key?(c.signatures, name) ->
              sig = c.signatures[name]
              indices = Defaults.slots(sig.params, args, f.target)
              values = Enum.map(args, &lower_expr(Defaults.value(&1), c))

              defaults =
                Enum.with_index(sig.params)
                |> Enum.map(fn {p, i} ->
                  if i not in indices,
                    do: op(n, c, :literal, Enum.at(sig.args, i), constant(p.fields.default))
                end)

              hidden = witnesses(f.target.fields.token, c)

              if sig.virtual do
                {:invoke, hidden ++ values}
              else
                {:direct, {name, indices, values, defaults ++ hidden, tail}}
              end

            true ->
              {:variant, {name, Enum.map(args, &lower_expr(&1, c))}}
          end
      end

    case {kind, args} do
      {:branch, {%Op{op: :literal, args: flag}, yes, no}} when is_boolean(flag) ->
        if flag, do: yes, else: no

      _ ->
        op(n, c, kind, t, args) |> order_operands()
    end
  end

  defp numeric_equality?(kind, _, _) when kind in ["Decimal", "Float"], do: true

  defp numeric_equality?({name, args}, table, seen),
    do: Enum.any?([name | args], &numeric_equality?(&1, table, seen))

  defp numeric_equality?(name, table, seen) do
    if name in seen do
      false
    else
      fields = Map.values(Map.get(table.records, name, %{}))
      payload = Enum.flat_map(Map.get(table.variants, name, []), &elem(&1, 1))
      Enum.any?(fields ++ payload, &numeric_equality?(&1, table, [name | seen]))
    end
  end

  defp witnesses(tok, c) do
    for arg <- Map.get(c.dispatch, tok.start, []) do
      case arg do
        i when is_integer(i) -> op(tok, c, :local, "#method", %{id: "Method#{i}", name: nil})
        ref -> op(tok, c, :function_ref, "#method", ref)
      end
    end
  end

  # Erlang leaves sibling expression evaluation order unspecified. Materialize
  # nontrivial operands left-to-right before a call, operator or construction.
  # Keep lazy Boolean operands inside their short-circuit expression.
  defp order_operands(%Op{op: :direct, args: {name, indices, values, defaults, tail}} = op) do
    ordered(%{op | op: :call}, values, fn args ->
      written = Map.new(Enum.zip(indices, args))
      positional = Enum.with_index(defaults, fn v, i -> v || Map.fetch!(written, i) end)
      {name, positional, tail}
    end)
  end

  defp order_operands(%Op{op: kind, args: values} = op)
       when kind in [:list, :cons, :tuple, :map, :set, :interpolate, :invoke] do
    ordered(op, values, &Function.identity/1)
  end

  defp order_operands(%Op{op: k, args: {name, values}} = op) when k in [:builtin, :runtime] do
    ordered(op, values, fn args -> {name, args} end)
  end

  defp order_operands(%Op{op: :variant, args: {name, values}} = op) do
    ordered(op, values, fn args -> {name, args} end)
  end

  defp order_operands(%Op{op: :record, args: {name, fields, layout}} = op) do
    {labels, values} = Enum.unzip(fields)

    ordered(op, values, fn args ->
      by_name = Map.new(Enum.zip(labels, args))

      {name,
       Enum.with_index(layout, fn key, i ->
         by_name[key] || %{op | op: :field, args: {Map.fetch!(by_name, ".."), i + 2}}
       end)}
    end)
  end

  defp order_operands(%Op{op: :operator, args: {operator, left, right}} = op)
       when operator not in ["&&", "||"] do
    ordered(op, [left, right], fn [a, b] -> {operator, a, b} end)
  end

  defp order_operands(op), do: op

  defp ordered(op, values, assemble) do
    single = length(values) < 2

    {args, bindings} =
      Enum.map_reduce(values, [], fn
        %Op{op: k} = value, acc when k in [:literal, :local] or single ->
          {value, acc}

        value, acc ->
          {first, last} = value.span
          local = %{value | op: :local, args: %{id: "Temp#{first}_#{last}", name: nil}}
          bind = %{value | op: :bind, type: "Unit", args: {local, value}}
          {local, [bind | acc]}
      end)

    result = %{op | args: assemble.(args)}

    if bindings == [],
      do: result,
      else: %{op | op: :block, args: Enum.reverse(bindings, [result])}
  end

  defp pattern(n, c) do
    f = n.fields
    t = type(n, c)

    case n.kind do
      :binding ->
        bind(c, f.name, t)

      :wildcard ->
        {op(n, c, :wildcard, t, nil), c}

      :unit ->
        {op(n, c, :literal, t, :unit), c}

      :literal ->
        {op(n, c, :literal, t, literal(f.token)), c}

      :interval ->
        {op(n, c, :local, t, %{id: "Range#{n.start}", name: nil}), c}

      :negative ->
        {op(n, c, :literal, t, -literal(f.token)), c}

      k when k in [:list, :tuple, :cons] ->
        {args, next} = Enum.map_reduce(f.items, c, &pattern/2)
        {op(n, c, k, t, args), next}

      :record_pattern ->
        {args, next} = Enum.map_reduce(f.args, c, &pattern/2)
        {op(n, c, :record, t, {f.name.text, args}), next}

      :constructor ->
        {args, next} = Enum.map_reduce(f.args, c, &pattern/2)
        {op(n, c, :variant, t, {f.name.text, args}), next}

      :binary_pattern ->
        {parts, next} = Enum.map_reduce(f.segments, c, &segment/2)
        {op(n, c, :binary, t, parts), next}
    end
  end

  defp bind(c, t, type), do: {binding(t, type), %{c | env: Map.put(c.env, t.text, t.start)}}

  defp segment(%{kind: :rest, fields: f} = n, c) do
    {value, next} =
      if f.name.kind == :wildcard,
        do: {op(n, c, :wildcard, "Bytes", nil), c},
        else: bind(c, f.name, "Bytes")

    {{value, :rest, [:binary]}, next}
  end

  defp segment(%{fields: f}, c) do
    {value, next} = pattern(f.value, c)

    {size, flags} =
      case f.size do
        nil ->
          <<sign, width::binary>> = f.format.text
          {bits, endian} = Integer.parse(width)
          signed = if sign == ?i, do: :signed, else: :unsigned
          order = if endian == "le", do: :little, else: :big
          {bits, [:integer, signed, order]}

        %{kind: :int} = size ->
          {literal(size), [:binary]}

        size ->
          {{:local, Map.fetch!(c.env, size.text)}, [:binary]}
      end

    {{value, size, flags}, next}
  end

  defp constant(%{kind: :unit}), do: :unit
  defp constant(%{kind: :literal, fields: f}), do: literal(f.token)
  defp constant(n), do: reject(n, "M4 supports literal constants only")

  defp literal(t) do
    if t.kind == :int and byte_size(t.text) > 4096,
      do: reject(t, "integer literal exceeds digit budget")

    Ternlo.Literal.value(t)
  end
end
