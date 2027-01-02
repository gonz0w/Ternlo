defmodule Ternlo.Checker do
  @moduledoc "Module semantic analysis. Successful checks retain inferred types by source span."
  alias Ternlo.Checker.{Symbols, Coverage, Obligations, Defaults, Imports, Core}
  alias Ternlo.Diagnostic
  import Ternlo.Checker.Types

  def check(tree, source, interfaces \\ %{}) do
    {tree, external} = Imports.resolve(tree, interfaces)
    {tree, external, contracts} = Ternlo.Checker.Interfaces.expand(tree, external)
    tree = Ternlo.Actors.expand(tree)
    items = tree.fields.items
    table = Map.put(Symbols.collect(external ++ items), :imported, tree.fields.imported)
    table = Map.put(table, :queries, Map.get(tree.fields, :queries, %{}))
    table = Ternlo.Checker.Interfaces.register(table, external ++ items, contracts)
    table = Ternlo.Actors.register(table, external ++ items, Imports.name(tree))
    {table, types} = Enum.reduce(Symbols.order(items), {table, %{}}, &definition/2)
    {:ok, %{tree: tree, table: table, functions: table.functions, types: types}}
  catch
    {:semantic, at, code, message} ->
      prefix = binary_part(source, 0, at.start)
      lines = :binary.split(prefix, "\n", [:global])

      loc = %{
        start: at.start,
        stop: at.stop,
        line: length(lines),
        column: 1 + length(String.to_charlist(List.last(lines)))
      }

      {:error, [Diagnostic.new(loc, code, message)]}
  end

  defp definition(%{kind: kind, fields: f} = item, {table, types}) do
    name = f.name.text

    state = %{
      table: %{table | vars: slots(table, name)},
      expected: nil,
      effects: 0,
      env: %{},
      subs: %{},
      types: %{},
      pure: true,
      checks: [],
      calls: [],
      loop: false,
      error: nil,
      constant: false
    }

    if kind == :constant do
      if Obligations.contains_result?(table.constants[name], table),
        do: fail(f.name, "E3001", "constants cannot hold a pending Result")

      {actual, s} = infer(f.value, %{state | constant: true}, table.constants[name])
      s = unify(s, table.constants[name], actual, f.value)
      {table, Map.merge(types, resolved_types(s))}
    else
      sig = table.functions[name]
      state = put_in(state.table[:bounds], sig.bounds)

      {output, error} =
        if f.error do
          {"Result", [ok, e]} = sig.result
          {ok, e}
        else
          {sig.result, nil}
        end

      s =
        Enum.zip(sig.params, sig.args)
        |> Enum.reduce(state, fn {%{fields: param}, type}, s ->
          s =
            if param.default do
              {v, ss} = infer(param.default, s, type)
              unify(%{ss | types: s.types}, type, v, param.default)
            else
              s
            end

          # Generated adapters have no user-written body. Their fixed parameter
          # names cannot shadow a source reference, even in a module named events.
          case f.body do
            %{kind: :runtime, fields: %{op: op}}
            when op in [:recover, :recover_trace, :snapshot] ->
              put_in(s.env[param.name.text], type)

            _ ->
              bind_name(s, param.name, type)
          end
        end)

      {actual, s} = infer(f.body, %{s | pure: f.pure, error: error}, output)
      # A bad tail can mask an earlier dropped Result. Prefer the actionable
      # obligation diagnostic when the declared return type also disagrees.
      s = check_return(s, output, actual, item, sig.args)
      {table, s} = Ternlo.Checker.Interfaces.resolve_calls(table, s, sig)
      args = Enum.map(sig.args, &resolve(&1, s.subs))
      result = resolve(sig.result, s.subs)

      if f.attributes != [] and result != "Unit",
        do: fail(f.name, "E4101", "tests must return Unit")

      for {t, at} <- s.checks do
        Ternlo.Actors.check_data(resolve(t, s.subs), at, s.table, MapSet.new())
      end

      resolved = resolved_types(s)
      for ty <- [result | args] ++ Map.values(resolved), do: Core.check_keys(ty, f.name)
      Obligations.check(item, args, resolved, table)
      # Only variables supplied by arguments can be generalized. In
      # particular a free parameter on an isolated None has no evidence.
      inputs = MapSet.new(Enum.flat_map(args, &variables/1))

      if Enum.any?(variables(result), &(not MapSet.member?(inputs, &1))),
        do: fail(f.name, "E1006", "ambiguous result type, add a signature")

      Enum.each(resolved, fn {{start, stop}, type} ->
        if Enum.any?(variables(type), &(not MapSet.member?(inputs, &1))),
          do:
            fail(
              %{start: start, stop: stop},
              "E1006",
              "ambiguous expression type, add an annotation"
            )
      end)

      table = put_in(table, [:functions, name], %{sig | args: args, result: result})
      {table, Map.merge(types, resolved)}
    end
  end

  defp check_return(s, output, actual, item, args) do
    unify(s, output, actual, item.fields.body)
  catch
    {:semantic, _, _, _} = mismatch ->
      Obligations.check(item, Enum.map(args, &resolve(&1, s.subs)), resolved_types(s), s.table)
      throw(mismatch)
  end

  defp resolved_types(s), do: Map.new(s.types, fn {key, t} -> {key, resolve(t, s.subs)} end)

  defp bind_name(s, tok, type) do
    if Map.has_key?(s.env, tok.text) or Map.has_key?(s.table.functions, tok.text) or
         MapSet.member?(s.table.imported, tok.text),
       do: Symbols.duplicate(tok)

    %{s | env: Map.put(s.env, tok.text, type)}
  end

  defp infer(node, s, expected \\ nil) do
    if s.constant and
         node.kind not in [
           :literal,
           :unit,
           :reference,
           :binary_op,
           :unary,
           :group,
           :if,
           :block,
           :call,
           :bytes
         ],
       do: fail(node, "E2002", "unsupported constant expression")

    outer = s.expected
    expected = resolve(expected, s.subs)
    {type, s} = expression(node.kind, node.fields, node, %{s | expected: expected})
    s = %{s | expected: outer}
    type = Core.narrow(type, expected, node, s)

    type =
      case {type, expected} do
        {{"pure fn", ts}, {"fn", _}} -> {"fn", ts}
        _ -> type
      end

    {type, put_in(s, [:types, {node.start, node.stop}], type)}
  end

  defp expression(:literal, f, _, s) do
    if f.token.kind in [:decimal, :float], do: Ternlo.Literal.value(f.token)
    {literal_type(f.token), s}
  end

  defp expression(:unit, _, _, s), do: {"Unit", s}
  defp expression(:group, f, _, s), do: infer(hd(f.items), s, s.expected)

  defp expression(:reference, f, _, s) do
    name = f.token.text

    cond do
      match?({:lease, _}, s.env[name]) ->
        fail(f.token, "E6001", "a lease may only be used by a scoped read")

      Map.has_key?(s.env, name) ->
        {s.env[name], s}

      Map.has_key?(s.table.constants, name) ->
        {s.table.constants[name], s}

      Map.has_key?(s.table.ctors, name) ->
        constructor(s, f.token, [])

      Map.has_key?(s.table.functions, name) ->
        sig = s.table.functions[name]
        if sig.test, do: fail(f.token, "E4101", "tests are only invoked by the test runner")

        {types, s} = specialize_call(sig, sig.args ++ [sig.result], s, f.token)
        {{if(sig.pure, do: "pure fn", else: "fn"), types}, s}

      true ->
        unknown(f.token)
    end
  end

  defp expression(:block, f, _, s) do
    last = length(f.items) - 1

    {t, ss} =
      Enum.with_index(f.items)
      |> Enum.reduce({"Unit", s}, fn {item, i}, {_, acc} ->
        {t, acc} = infer(item, acc, if(i == last, do: s.expected))

        acc =
          if i < last do
            if Obligations.contains_result?(resolve(t, acc.subs), acc.table),
              do: fail(item, "E3001", "discarded Result, match it or propagate with ?")

            unify(acc, "Unit", t, item)
          else
            acc
          end

        {t, acc}
      end)

    {t, %{ss | env: s.env}}
  end

  defp expression(:let, f, _, s) do
    {value, s} = infer(f.value, s, if(f.type, do: Symbols.type(s.table, f.type)))
    s = if f.type, do: unify(s, Symbols.type(s.table, f.type), value, f.value), else: s

    unless irrefutable?(f.pattern),
      do: fail(f.pattern, "E2044", "let requires an irrefutable binding")

    {"Unit", pattern(f.pattern, value, s)}
  end

  defp expression(:unary, f, _, s) do
    {actual, s} = infer(f.value, s)
    kind = resolve(actual, s.subs)

    t =
      cond do
        f.op.text == "!" -> "Bool"
        kind in ["Decimal", "Float"] -> kind
        true -> "Int"
      end

    {t, unify(s, t, actual, f.value)}
  end

  defp expression(:binary_op, f, _, s) do
    {left, s} = infer(f.left, s)
    {right, s} = infer(f.right, s)
    op = f.op.text

    cond do
      op in ["==", "!="] ->
        s = unify(s, left, right, f.right)

        if Obligations.contains_result?(resolve(left, s.subs), s.table),
          do: fail(f.op, "E3001", "handle Results before comparison")

        unless Core.comparable?(resolve(left, s.subs), s.table),
          do: fail(f.op, "E1001", "equality requires comparable values")

        {"Bool", s}

      true ->
        kind = resolve(left, s.subs)

        t =
          cond do
            op in ["&&", "||"] ->
              "Bool"

            kind == "Decimal" and op == "/" ->
              fail(f.op, "E8003", "use decimal.divide with explicit scale and rounding")

            kind in ["Float", "Decimal"] and op != "%" ->
              kind

            true ->
              "Int"
          end

        output = if op in ["<", "<=", ">", ">="], do: "Bool", else: t
        {output, s |> unify(t, left, f.left) |> unify(t, right, f.right)}
    end
  end

  defp expression(:using, f, n, s) do
    s = effect(s, false, n)

    if s.error != "CallError",
      do: fail(n, "E6002", "using requires a function returning ! CallError")

    case f.acquire do
      %{
        kind: :propagate,
        fields: %{
          value: %{
            kind: :call,
            fields: %{
              target: %{kind: :member, fields: %{receiver: grant, name: %{text: "open_read"}}},
              args: []
            }
          }
        }
      } ->
        {t, s} = infer(grant, s)
        s = unify(s, "ReadFile", t, grant)
        {out, ss} = infer(f.body, bind_name(s, f.name, {:lease, f.name.start}), s.expected)
        {out, %{ss | env: s.env}}

      _ ->
        fail(f.acquire, "E6002", "expected using name = grant.open_read()? { ... }")
    end
  end

  defp expression(:runtime, %{op: :read_all, args: [receiver | args]}, node, s) do
    case receiver do
      %{kind: :reference, fields: %{token: tok}} ->
        unless match?({:lease, _}, s.env[tok.text]),
          do: fail(receiver, "E6001", "expected a live scoped lease")

        s = put_in(s, [:types, {receiver.start, receiver.stop}], "#lease")

        {{"Result", ["Bytes", "CallError"]},
         arguments(effect(s, false, node), tok, args, ["Int"])}

      _ ->
        fail(receiver, "E6001", "expected a scoped lease binding")
    end
  end

  defp expression(:runtime, %{op: op, args: args, key: types}, node, s)
       when op in [:next, :reply] do
    params = Enum.map(types, &Symbols.type(s.table, &1))
    {{"#transition", params}, arguments(s, Map.put(node, :text, op), args, params)}
  end

  defp expression(:runtime, %{op: op, args: args, signature: {types, result}}, node, s)
       when op in [:recover, :recover_trace, :snapshot] do
    params = Enum.map(types, &Symbols.type(s.table, &1))
    {Symbols.type(s.table, result), arguments(s, Map.put(node, :text, op), args, params)}
  end

  defp expression(:runtime, %{op: :deadline, args: args}, node, s) do
    {"Deadline",
     arguments(effect(s, false, node), Map.put(node, :text, "after_ms"), args, ["Int"])}
  end

  defp expression(:runtime, %{op: op, args: [receiver | args], key: key}, node, s) do
    {owner, s} = infer(receiver, effect(s, false, node))
    {params, out} = Ternlo.Actors.signature(s.table, op, key, resolve(owner, s.subs), node)
    {out, arguments(s, Map.put(node, :text, op), args, params)}
  end

  defp expression(:call, f, _, s), do: call(f.target, f.args, s)
  defp expression(:pipeline, f, _, s), do: call(f.target, [f.input | f.args], s)

  defp expression(:member, f, _, s) do
    {owner, s} = infer(f.receiver, s)
    type = resolve(owner, s.subs)

    field =
      if type == "Grants",
        do:
          %{
            "output" => "Output",
            "supervisor" => "SupervisorGrant",
            "input" => "ReadFile",
            "packages" => "Packages"
          }[f.name.text],
        else: get_in(s.table.records, [base(type), f.name.text])

    if is_nil(field), do: fail(f.name, "E1004", "#{show(type)} has no field '#{f.name.text}'")
    {hd(specialize(s.table, type, [field])), s}
  end

  defp expression(:propagate, f, node, s) do
    unless s.error, do: fail(node, "E3002", "? requires an enclosing fallible function")
    {value, s} = infer(f.value, s)
    ok = make_ref()
    s = unify(s, {"Result", [ok, s.error]}, value, node)
    {ok, s}
  end

  defp expression(:if, f, _, s) do
    {condition, s} = infer(f.condition, s)
    s = unify(s, "Bool", condition, f.condition)
    {yes, s} = infer(f.then, s, s.expected)
    {no, s} = if f.else, do: infer(f.else, s, s.expected), else: {"Unit", s}
    {yes, unify(s, yes, no, f.else || f.then)}
  end

  defp expression(:match, f, node, s) do
    {value, s} = infer(f.value, s)
    output = make_ref()

    s =
      Enum.reduce(f.arms, s, fn %{fields: arm}, acc ->
        scope = pattern(arm.pattern, value, acc)

        scope =
          if arm.guard do
            {test, g} = infer(arm.guard, %{scope | pure: true, error: nil, loop: false})
            g = unify(g, "Bool", test, arm.guard)
            %{g | pure: acc.pure, error: acc.error, loop: acc.loop}
          else
            scope
          end

        {body, scope} = infer(arm.body, scope, s.expected)
        unify(%{scope | env: acc.env}, output, body, arm.body)
      end)

    Coverage.check(f.arms, resolve(value, s.subs), s.table, node)
    {output, s}
  end

  defp expression(:bytes, f, _, s) do
    s =
      Enum.reduce(f.items, s, fn item, acc ->
        if item.kind != :literal or item.fields.token.kind != :int,
          do: fail(item, "E1005", "byte literals require integer constants")

        check_width(item, "u8")
        {_, acc} = infer(item, acc)
        acc
      end)

    {"Bytes", s}
  end

  defp expression(:tuple, f, _, s) do
    types = Enum.map(f.items, fn _ -> make_ref() end)
    t = {"#tuple", types}
    s = if s.expected, do: unify(s, s.expected, t, hd(f.items)), else: s
    {t, arguments(s, nil, f.items, types)}
  end

  defp expression(:map, f, n, s) do
    [k, v] =
      case s.expected do
        {"Map", args} -> args
        _ -> [make_ref(), make_ref()]
      end

    keys = Enum.take_every(f.items, 2) |> Enum.map(&Core.literal_key/1)
    if Enum.uniq(keys) != keys, do: fail(n, "E8001", "duplicate map literal key")
    {{"Map", [k, v]}, arguments(s, nil, f.items, Enum.flat_map(keys, fn _ -> [k, v] end))}
  end

  defp expression(:set, f, _, s) do
    x =
      case s.expected do
        {"Set", [x]} -> x
        _ -> make_ref()
      end

    {{"Set", [x]}, arguments(s, nil, f.items, List.duplicate(x, length(f.items)))}
  end

  defp expression(:cons, f, _, s) do
    x = make_ref()
    t = {"List", [x]}
    {t, arguments(s, nil, f.items, List.duplicate(x, length(f.items) - 1) ++ [t])}
  end

  defp expression(:loop, f, _, s) do
    unless irrefutable?(f.pattern),
      do: fail(f.pattern, "E2044", "loop requires irrefutable pattern")

    x = make_ref()
    {src, ss} = infer(f.source, s)
    ss = pattern(f.pattern, x, iterable(ss, src, x, f.source))
    {body, ss} = infer(f.body, %{ss | loop: true}, "Unit")
    {"Unit", unify(%{ss | env: s.env, loop: s.loop}, "Unit", body, f.body)}
  end

  defp expression(k, _, n, s) when k in [:break, :continue] do
    unless s.loop, do: fail(n, "E8002", "#{k} requires an enclosing loop")
    {"Unit", s}
  end

  defp expression(:list, f, _, s) do
    elem =
      case s.expected do
        {"List", [t]} -> t
        _ -> make_ref()
      end

    {{"List", [elem]}, arguments(s, nil, f.items, List.duplicate(elem, length(f.items)))}
  end

  defp expression(:interpolate, f, _, s) do
    s =
      Enum.reduce(f.parts, s, fn
        v, acc when is_binary(v) ->
          acc

        n, acc ->
          {t, acc} = infer(n, acc)

          unless resolve(t, acc.subs) in ~w(String Int Bool),
            do: fail(n, "S1002", "interpolation only accepts String, Int or Bool")

          acc
      end)

    {"String", s}
  end

  defp expression(:comprehension, f, _, s) do
    unless irrefutable?(f.pattern),
      do: fail(f.pattern, "E2044", "expected irrefutable generator pattern")

    x = make_ref()
    {source, ss} = infer(f.source, %{s | pure: true, error: nil, loop: false})
    ss = pattern(f.pattern, x, iterable(ss, source, x, f.source))

    ss =
      if f.guard do
        {t, ss} = infer(f.guard, ss)
        unify(ss, "Bool", t, f.guard)
      else
        ss
      end

    expected =
      case s.expected do
        {"List", [elem]} -> elem
        _ -> nil
      end

    {v, ss} = infer(f.body, ss, expected)
    {{"List", [v]}, %{ss | env: s.env, pure: s.pure, error: s.error, loop: s.loop}}
  end

  defp expression(:projection, f, node, s) do
    case s.expected do
      {k, [owner, _]} when k in ["fn", "pure fn"] ->
        field = get_in(s.table.records, [base(owner), f.name.text]) || unknown(f.name)
        {{"pure fn", [owner, hd(specialize(s.table, owner, [field]))]}, s}

      _ ->
        fail(node, "E1006", "field projection needs a callback signature")
    end
  end

  defp expression(:lambda, f, node, s) do
    {args, out, pure} =
      case s.expected do
        {kind, types} when kind in ["fn", "pure fn"] ->
          {args, [out]} = Enum.split(types, -1)
          if length(args) != length(f.params), do: fail(node, "E1003", "lambda arity mismatch")
          {args, out, kind == "pure fn"}

        _ ->
          {Enum.map(f.params, fn _ -> make_ref() end), nil, false}
      end

    env = Map.reject(s.env, fn {_, t} -> match?({:lease, _}, t) end)

    ss =
      Enum.zip(f.params, args)
      |> Enum.reduce(
        %{
          s
          | pure: pure or (s.pure and not match?({"fn", _}, s.expected)),
            error: nil,
            env: env,
            loop: false
        },
        fn {tok, t}, ss ->
          bind_name(ss, tok, t)
        end
      )

    {v, ss} = infer(f.body, ss, out)
    kind = if ss.effects == s.effects, do: "pure fn", else: "fn"

    {{kind, args ++ [v]},
     %{ss | env: s.env, pure: s.pure, error: s.error, effects: s.effects, loop: s.loop}}
  end

  defp expression(kind, _, node, _), do: fail(node, "E1005", "#{kind} is unsupported here")

  defp iterable(s, source, x, at) do
    kind = if base(resolve(source, s.subs)) == "Vector", do: "Vector", else: "List"
    unify(s, {kind, [x]}, source, at)
  end

  defp irrefutable?(%{kind: :tuple, fields: f}), do: Enum.all?(f.items, &irrefutable?/1)
  defp irrefutable?(%{kind: :record_pattern, fields: f}), do: Enum.all?(f.args, &irrefutable?/1)
  defp irrefutable?(n), do: n.kind in [:binding, :wildcard, :unit]
  defp literal_type(%{kind: :float}), do: "Float"
  defp literal_type(%{kind: :decimal}), do: "Decimal"
  defp literal_type(%{kind: :int}), do: "Int"
  defp literal_type(%{kind: :keyword}), do: "Bool"
  defp literal_type(_), do: "String"

  defp unknown(name), do: fail(name, "E1004", "unknown name '#{name.text}'")

  defp call(%{kind: :reference, fields: %{token: tok}} = target, args, s) do
    name = tok.text

    cond do
      Map.has_key?(s.table.records, name) ->
        type =
          case slots(s.table, name) do
            [] -> name
            vars -> {name, Enum.map(vars, fn _ -> make_ref() end)}
          end

        fields =
          Map.new(s.table.records[name], fn {k, t} -> {k, hd(specialize(s.table, type, [t]))} end)

        update = Enum.any?(args, &(&1.kind == :named and &1.fields.name.text == ".."))

        if update and length(args) < 2,
          do: fail(tok, "E1003", "a record update must change a field")

        fields = if update, do: Map.put(fields, "..", type), else: fields

        {missing, s} =
          Enum.reduce(args, {fields, s}, fn arg, {remaining, acc} ->
            if arg.kind != :named, do: fail(arg, "E1003", "#{name} requires named fields")
            label = arg.fields.name
            expected = remaining[label.text]

            if is_nil(expected),
              do: fail(label, "E1003", "unknown or repeated field '#{label.text}' on #{name}")

            {t, acc} = infer(arg.fields.value, acc, expected)
            {Map.delete(remaining, label.text), unify(acc, expected, t, arg.fields.value)}
          end)

        if not update and map_size(missing) > 0,
          do: fail(tok, "E1003", "missing fields: " <> Enum.join(Map.keys(missing), ", "))

        {type, s}

      Map.has_key?(s.table.ctors, name) ->
        constructor(s, tok, args)

      Map.has_key?(s.table.functions, name) ->
        sig = s.table.functions[name]
        if sig.test, do: fail(tok, "E4101", "tests are only invoked by the test runner")
        if s.constant, do: fail(tok, "E2002", "constants cannot call user functions")

        s = effect(s, sig.pure, tok)
        {[result | params], s} = specialize_call(sig, [sig.result | sig.args], s, tok)
        s = if s.expected && is_reference(result), do: unify(s, result, s.expected, tok), else: s
        indices = Defaults.slots(sig.params, args, tok)

        {result,
         arguments(
           s,
           tok,
           Enum.map(args, &Defaults.value/1),
           Enum.map(indices, &Enum.at(params, &1))
         )}

      Map.has_key?(s.env, name) ->
        {type, s} = infer(target, s)
        invoke(s, tok, type, args)

      Core.library?(name) ->
        if s.constant, do: fail(tok, "E2002", "library call in constant")

        {params, result} =
          case name do
            "std.sql." <> query -> Ternlo.SQL.signature(s.table.queries, query, tok)
            _ -> Core.signature(name, tok)
          end

        s =
          arguments(
            effect(
              s,
              not String.starts_with?(name, [
                "std.task.",
                "std.assert.",
                "std.sql.",
                "std.http.",
                "std.db.",
                "std.cluster."
              ]),
              tok
            ),
            tok,
            args,
            params
          )

        s =
          if name in ["std.task.await", "std.task.all", "std.task.parallel"] do
            {"Result", [t, _]} = result
            %{s | checks: [{t, tok} | s.checks]}
          else
            s
          end

        if name == "std.assert.equal" and
             not Core.comparable?(resolve(hd(params), s.subs), s.table),
           do: fail(tok, "E1001", "assertion requires comparable values")

        {result, s}

      true ->
        unknown(tok)
    end
  end

  defp call(
         %{
           kind: :member,
           fields: %{receiver: %{kind: :reference, fields: %{token: tok}}, name: %{text: "parse"}}
         },
         args,
         s
       ) do
    {type, _, _} = s.table.refinements[tok.text] || unknown(tok)
    {{"Option", [tok.text]}, arguments(s, tok, args, [type])}
  end

  defp call(%{kind: :member, fields: %{receiver: r, name: %{text: "value"} = tok}}, [], s) do
    {v, s} = infer(r, s)
    {type, _, _} = s.table.refinements[resolve(v, s.subs)] || unknown(tok)
    {type, s}
  end

  defp call(target, args, s) do
    {t, s} = infer(target, s)
    invoke(s, Map.put(target, :text, "callback"), t, args)
  end

  defp invoke(s, tok, type, args) do
    case resolve(type, s.subs) do
      {k, ts} when k in ["fn", "pure fn"] ->
        {params, [out]} = Enum.split(ts, -1)
        {out, arguments(effect(s, k == "pure fn", tok), tok, args, params)}

      _ ->
        fail(tok, "E1001", "value is not callable")
    end
  end

  defp effect(s, true, _), do: s
  defp effect(%{pure: true}, _, tok), do: fail(tok, "E2001", "ordinary call in a pure context")
  defp effect(s, _, _), do: %{s | effects: s.effects + 1}

  defp constructor(s, tok, args) do
    [result | params] = ctor(s, s.table.ctors[tok.text])
    {result, arguments(s, tok, args, params)}
  end

  defp specialize_call(sig, types, s, at) do
    {vars, methods} = Enum.unzip(sig.witnesses)
    {ts, rest} = Enum.split(instantiate(types ++ sig.bounds ++ vars, sig.generic), length(types))
    {sealed, actual} = Enum.split(rest, length(sig.bounds))
    calls = if methods == [], do: s.calls, else: [{at, Enum.zip(actual, methods)} | s.calls]
    {ts, %{s | checks: Enum.map(sealed, &{&1, at}) ++ s.checks, calls: calls}}
  end

  defp ctor(s, [result | _] = sig), do: instantiate(sig, slots(s.table, base(result)))

  defp arguments(s, tok, args, params) do
    arity(tok, args, params)

    Enum.zip(args, params)
    |> Enum.sort_by(fn {arg, _} -> arg.kind in [:lambda, :projection] end)
    |> Enum.reduce(s, fn {arg, expected}, acc ->
      {t, acc} = infer(arg, acc, expected)
      unify(acc, expected, t, arg)
    end)
  end

  defp arity(tok, args, params) do
    if length(args) != length(params),
      do:
        fail(
          tok,
          "E1003",
          "#{tok.text} expects #{length(params)} arguments, received #{length(args)}"
        )
  end

  defp pattern(%{kind: k, fields: f} = pat, type, s) do
    s =
      case k do
        :unit ->
          unify(s, type, "Unit", pat)

        :literal ->
          unify(s, type, literal_type(f.token), pat)

        k when k in [:interval, :negative] ->
          unify(s, type, "Int", pat)

        :wildcard ->
          s

        :binding ->
          bind_name(s, f.name, type)

        :record_pattern ->
          name = f.name.text
          vars = slots(s.table, name)
          result = if vars == [], do: name, else: {name, Enum.map(vars, fn _ -> make_ref() end)}
          fields = Enum.map(s.table.layouts[name], &s.table.records[name][&1])

          Enum.zip(f.args, specialize(s.table, result, fields))
          |> Enum.reduce(unify(s, type, result, pat), fn {p, t}, acc ->
            if Map.get(p.fields, :omitted, false) and
                 Obligations.contains_result?(resolve(t, acc.subs), s.table),
               do: fail(p, "E3001", "omitted field discards a Result")

            pattern(p, t, acc)
          end)

        :constructor ->
          signature = s.table.ctors[f.name.text] || unknown(f.name)
          [result | payload] = ctor(s, signature)
          arity(f.name, f.args, payload)
          s = unify(s, type, result, pat)

          Enum.zip(f.args, payload)
          |> Enum.reduce(s, fn {sub, t}, acc -> pattern(sub, t, acc) end)

        k when k in [:tuple, :list, :cons] ->
          x = make_ref()
          list = {"List", [x]}

          {shape, ts} =
            case k do
              :tuple ->
                ts = Enum.map(f.items, fn _ -> make_ref() end)
                {{"#tuple", ts}, ts}

              :list ->
                {list, List.duplicate(x, length(f.items))}

              :cons ->
                {list, List.duplicate(x, length(f.items) - 1) ++ [list]}
            end

          Enum.zip(f.items, ts)
          |> Enum.reduce(unify(s, type, shape, pat), fn {p, t}, acc -> pattern(p, t, acc) end)

        :binary_pattern ->
          s = unify(s, type, "Bytes", pat)
          {s, _} = Enum.reduce(f.segments, {s, MapSet.new()}, &segment/2)
          s
      end

    put_in(s, [:types, {pat.start, pat.stop}], type)
  end

  defp segment(%{kind: :rest, fields: f}, {s, unsigned}) do
    if f.name.kind == :wildcard,
      do: {s, unsigned},
      else: {bind_name(s, f.name, "Bytes"), unsigned}
  end

  defp segment(%{fields: f}, {s, unsigned}) do
    case f.size do
      nil ->
        if f.value.kind in [:literal, :negative], do: check_width(f.value, f.format.text)

        unsigned =
          if f.value.kind == :binding and String.starts_with?(f.format.text, "u"),
            do: MapSet.put(unsigned, f.value.fields.name.text),
            else: unsigned

        {pattern(f.value, "Int", s), unsigned}

      size ->
        if size.kind == :name and not MapSet.member?(unsigned, size.text),
          do: fail(size, "E2101", "length must refer to an earlier unsigned field")

        {pattern(f.value, "Bytes", s), unsigned}
    end
  end

  defp check_width(node, format) do
    <<sign, width::binary>> = format
    {bits, _} = Integer.parse(width)
    limit = Integer.pow(2, if(sign == ?u, do: bits, else: bits - 1))
    min = if sign == ?u, do: 0, else: -limit
    digits = node.fields.token.text |> String.replace("_", "") |> String.trim_leading("0")
    if byte_size(digits) > 20, do: fail(node, "E2102", "literal outside #{format} range")
    value = String.to_integer("0" <> digits) * if(node.kind == :negative, do: -1, else: 1)
    if value < min or value >= limit, do: fail(node, "E2102", "literal outside #{format} range")
  end
end
