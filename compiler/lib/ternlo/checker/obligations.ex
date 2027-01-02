defmodule Ternlo.Checker.Obligations do
  @moduledoc false
  import Ternlo.Checker.Types

  # A pending binding stays live until it is returned, propagated, matched,
  # or transferred into another checked binding or call. Branch joins use
  # union: both paths must discharge the obligation.
  def check(%{fields: f}, args, types, table) do
    ctx = %{types: types, table: table}

    pending =
      Enum.zip(f.params, args)
      |> Enum.reduce(%{}, fn {param, type}, acc ->
        bind(param.fields.name, type, acc, ctx)
      end)

    walk(f.body, pending, ctx) |> discharged()
  end

  defp type(ctx, n), do: Map.fetch!(ctx.types, {n.start, n.stop})

  # Visit a named type once even for recursive types or shared record subtrees.
  def contains_result?(t, table), do: search([t], table, MapSet.new())
  defp search([], _, _), do: false
  defp search([{"Result", _} | _], _, _), do: true

  defp search([{k, _} | rest], table, seen) when k in ["fn", "pure fn"],
    do: search(rest, table, seen)

  defp search([{k, args} | rest], table, seen), do: search([k | args] ++ rest, table, seen)

  defp search([t | rest], table, seen) do
    if MapSet.member?(seen, t) do
      search(rest, table, seen)
    else
      fields = Map.values(Map.get(table.records, t, %{}))
      payloads = Enum.flat_map(Map.get(table.variants, t, []), &elem(&1, 1))
      search(fields ++ payloads ++ rest, table, MapSet.put(seen, t))
    end
  end

  defp pending?(ctx, node), do: contains_result?(type(ctx, node), ctx.table)

  defp discharged(pending) when map_size(pending) == 0, do: :ok

  defp discharged(pending) do
    {name, at} = Enum.min_by(pending, fn {_, t} -> t.start end)

    if is_tuple(name),
      do: fail(at, "E3001", "a later argument may propagate before this Result is transferred")

    fail(at, "E3001", "Result in '#{name}' is not handled on every path")
  end

  defp bind(tok, type, pending, ctx) do
    if contains_result?(type, ctx.table), do: Map.put(pending, tok.text, tok), else: pending
  end

  defp introduce(%{kind: :binding, fields: f} = node, pending, ctx),
    do: bind(f.name, type(ctx, node), pending, ctx)

  defp introduce(%{kind: k, fields: f}, pending, ctx) when k in [:constructor, :record_pattern],
    do: Enum.reduce(f.args, pending, &introduce(&1, &2, ctx))

  defp introduce(%{kind: :wildcard} = node, pending, ctx) do
    if pending?(ctx, node), do: fail(node, "E3001", "wildcard discards a Result")
    pending
  end

  defp introduce(%{kind: k, fields: f}, pending, ctx) when k in [:list, :tuple, :cons],
    do: Enum.reduce(f.items, pending, &introduce(&1, &2, ctx))

  defp introduce(_, pending, _), do: pending

  defp walk(%{kind: k, fields: f} = node, pending, ctx) do
    case k do
      :using ->
        remaining = walk(f.acquire.fields.value.fields.target.fields.receiver, pending, ctx)
        discharged(remaining)
        walk(f.body, remaining, ctx)

      :runtime ->
        Enum.reduce(f.args, pending, &walk(&1, &2, ctx))

      :interpolate ->
        Enum.reduce(f.parts, pending, fn n, acc ->
          if is_binary(n), do: acc, else: walk(n, acc, ctx)
        end)

      :loop ->
        if pending?(ctx, f.source), do: fail(node, "E3001", "handle Results before iteration")
        remaining = walk(f.source, pending, ctx)
        discharged(remaining)
        walk(f.body, %{}, ctx) |> discharged()
        remaining

      k when k in [:break, :continue] ->
        discharged(pending)
        pending

      :tuple ->
        transfer(f.items, pending, ctx, fn _, _, _ -> :ok end)

      k when k in [:list, :cons, :map, :set] ->
        if pending?(ctx, node), do: fail(node, "E3001", "handle Results before collecting them")
        Enum.reduce(f.items, pending, &walk(&1, &2, ctx))

      :projection ->
        pending

      :lambda ->
        {_, types} = type(ctx, node)

        if Enum.any?(Enum.drop(types, -1), &contains_result?(&1, ctx.table)),
          do: fail(node, "E3001", "handle Results before passing to lambdas")

        walk(f.body, %{}, ctx) |> discharged()
        pending

      :comprehension ->
        if pending?(ctx, f.source) or pending?(ctx, node),
          do: fail(node, "E3001", "handle Results before collecting them")

        pending = walk(f.source, pending, ctx)
        if f.guard, do: walk(f.guard, %{}, ctx) |> discharged()
        walk(f.body, %{}, ctx) |> discharged()
        pending

      :reference ->
        Map.delete(pending, f.token.text)

      :block ->
        remaining = Enum.reduce(f.items, pending, &walk(&1, &2, ctx))
        discharged(Map.drop(remaining, Map.keys(pending)))
        remaining

      :let ->
        remaining = walk(f.value, pending, ctx)
        introduce(f.pattern, remaining, ctx)

      :group ->
        walk(hd(f.items), pending, ctx)

      :if ->
        before = walk(f.condition, pending, ctx)
        yes = walk(f.then, before, ctx)
        no = if f.else, do: walk(f.else, before, ctx), else: before
        Map.merge(yes, no)

      :match ->
        before = walk(f.value, pending, ctx)

        Enum.reduce(f.arms, %{}, fn %{fields: arm}, joined ->
          local = introduce(arm.pattern, before, ctx)

          if arm.guard do
            # A failed guard continues matching. No guard can be relied on
            # to consume a Result for the selected arm.
            walk(arm.guard, local, ctx)
          end

          after_arm = walk(arm.body, local, ctx)
          discharged(Map.drop(after_arm, Map.keys(before)))
          Map.merge(joined, after_arm)
        end)

      :propagate ->
        remaining = walk(f.value, pending, ctx)
        discharged(remaining)
        remaining

      :member ->
        if pending?(ctx, f.receiver),
          do: fail(node, "E3001", "field selection may discard a pending Result")

        walk(f.receiver, pending, ctx)

      k when k in [:call, :pipeline] ->
        if base(type(ctx, node)) in ["List", "Map", "Set", "Vector"] and pending?(ctx, node),
          do: fail(node, "E3001", "handle Results before collecting them")

        args = if k == :pipeline, do: [f.input | f.args], else: f.args
        call(f.target, args, pending, ctx)

      :binary_op ->
        left = walk(f.left, pending, ctx)
        right = walk(f.right, left, ctx)
        if f.op.text in ["&&", "||"], do: Map.merge(left, right), else: right

      :unary ->
        walk(f.value, pending, ctx)

      kind when kind in [:literal, :unit, :bytes] ->
        pending
    end
  end

  defp call(target, args, pending, ctx) do
    name = if target.kind == :reference, do: target.fields.token.text
    sig = ctx.table.functions[name]

    pending =
      case target do
        %{kind: :reference} ->
          pending

        # Refinement calls have special typing rules in Checker.call/3.
        %{kind: :member, fields: %{name: %{text: "parse"}, receiver: %{kind: :reference}}} ->
          pending

        %{kind: :member, fields: %{name: %{text: "value"}, receiver: receiver}} when args == [] ->
          walk(receiver, pending, ctx)

        _ ->
          walk(target, pending, ctx)
      end

    transfer(args, pending, ctx, fn arg, value, index ->
      if arg.kind == :named and arg.fields.name.text == "..",
        do: fail(value, "E3001", "cannot overwrite pending Results")

      if (sig != nil and (sig.generic != [] or variables(Enum.at(sig.args, index)) != [])) or
           (is_nil(sig) and not Map.has_key?(ctx.table.ctors, name) and
              not Map.has_key?(ctx.table.records, name)) do
        fail(
          value,
          "E3001",
          "cannot pass a pending Result into an unconstrained generic parameter"
        )
      end
    end)
  end

  # Evaluate fields and arguments in written order. Keep each completed
  # pending value live until the whole tuple, record or call takes ownership.
  defp transfer(args, pending, ctx, validate) do
    {remaining, held} =
      Enum.with_index(args)
      |> Enum.reduce({pending, []}, fn {arg, index}, {acc, held} ->
        value = if arg.kind == :named, do: arg.fields.value, else: arg

        pending_value = pending?(ctx, value)
        if pending_value, do: validate.(arg, value, index)

        acc = walk(value, acc, ctx)

        if pending_value do
          key = {:argument, value.start}
          {Map.put(acc, key, value), [key | held]}
        else
          {acc, held}
        end
      end)

    Map.drop(remaining, held)
  end
end
