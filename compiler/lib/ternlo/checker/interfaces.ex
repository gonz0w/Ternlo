defmodule Ternlo.Checker.Interfaces do
  @moduledoc "Explicit owner implementations and statically selected method witnesses."
  import Ternlo.Checker.Types
  alias Ternlo.Node

  def expand(tree, external) do
    items = tree.fields.items
    all = items ++ external
    contracts = for %{kind: :interface, fields: f} <- all, into: %{}, do: {f.name.text, f}

    owners =
      for %{kind: k, fields: f} <- items,
          k in [:record, :variants, :refinement],
          into: %{},
          do: {f.name.text, f}

    methods =
      for {key, i} <- Enum.sort(contracts), method <- i.methods do
        m = method.fields
        validate(method)

        unless match?(
                 [%{fields: %{type: %{fields: %{name: %{text: "Self"}, args: []}}}} | _],
                 m.params
               ),
               do: fail(method, "E8101", "first parameter must have type Self")

        name = dispatch(key, m.name.text)

        %{
          method
          | fields:
              Map.merge(m, %{
                name: %{m.name | text: name},
                generics: [%{m.name | text: "Self"} | i.params],
                virtual: true,
                public: i.public,
                attributes: []
              })
        }
      end

    expanded =
      Enum.flat_map(items, fn
        %{kind: :impl, fields: f} = impl ->
          key = f.contract.fields.name.text
          owner = f.owner.fields.name.text
          i = contracts[key] || fail(impl, "E8101", "unknown interface #{key}")
          type = owners[owner] || fail(impl, "E8102", "implementations require a local data type")

          unless f.attributes == [] and length(f.contract.fields.args) == length(i.params) and
                   length(type.params) == length(f.generics) and
                   Enum.map(f.owner.fields.args, fn
                     %{kind: :type, fields: a} -> {a.name.text, a.args}
                     _ -> nil
                   end) ==
                     Enum.map(f.generics, &{&1.text, []}),
                 do:
                   fail(impl, "E8102", "implement the complete type with its distinct parameters")

          if names(i.methods) != names(f.methods),
            do: fail(impl, "E8102", "implementation must define every method exactly once")

          for method <- f.methods do
            validate(method)
            m = method.fields

            label =
              "$impl$" <> String.replace(key, ".", "$") <> "$" <> owner <> "$" <> m.name.text

            method = substitute(method, f.owner)

            %{
              method
              | fields:
                  Map.merge(method.fields, %{
                    name: %{m.name | text: label},
                    generics: f.generics,
                    public: type.public and i.public,
                    attributes: [],
                    contract: f.contract,
                    owner: f.owner,
                    method: m.name.text
                  })
            }
          end

        item ->
          [item]
      end)

    keys = MapSet.new(Map.keys(contracts))
    {put_in(tree.fields.items, rewrite(expanded, keys)), external ++ methods, contracts}
  end

  defp validate(%{fields: m} = n) do
    if m.generics != [] or is_nil(m.output) or
         Enum.any?(m.params, &(is_nil(&1.fields.type) or not is_nil(&1.fields.default))),
       do:
         fail(
           n,
           "E8101",
           "methods require full signatures without defaults or method type parameters"
         )
  end

  defp names(ms), do: Enum.sort(Enum.map(ms, & &1.fields.name.text))
  defp dispatch(i, m), do: "$dispatch$" <> i <> "$" <> m

  defp substitute(%Node{kind: :type, fields: %{name: %{text: "Self"}, args: []}}, owner),
    do: owner

  defp substitute(%Node{} = n, owner), do: descend(n, &substitute(&1, owner))
  defp substitute(xs, owner) when is_list(xs), do: Enum.map(xs, &substitute(&1, owner))
  defp substitute(x, _), do: x

  defp rewrite(
         %Node{
           kind: :member,
           fields: %{receiver: %{kind: :reference, fields: %{token: tok}}, name: m}
         } = n,
         keys
       ) do
    if MapSet.member?(keys, tok.text) do
      %{n | kind: :reference, fields: %{token: %{m | text: dispatch(tok.text, m.text)}}}
    else
      n
    end
  end

  defp rewrite(%Node{} = n, keys), do: descend(n, &rewrite(&1, keys))
  defp rewrite(xs, keys) when is_list(xs), do: Enum.map(xs, &rewrite(&1, keys))
  defp rewrite(x, _), do: x
  defp descend(n, fun), do: %{n | fields: Map.new(n.fields, fn {k, v} -> {k, fun.(v)} end)}

  def register(table, items, contracts) do
    table = Map.merge(table, %{dispatch: %{}, implementations: %{}})

    Enum.reduce(items, table, fn
      %{kind: :function, fields: f}, t ->
        name = f.name.text
        sig = t.functions[name]

        witnesses =
          if sig.virtual do
            [{{"#constraint", sig.generic}, name}]
          else
            for b <- Map.get(f, :contracts, []),
                key = b.fields.name.text,
                i = contracts[key] || fail(b, "E8101", "unknown interface #{key}"),
                m <- i.methods do
              if length(b.fields.args) != length(i.params) or (f.public and not i.public),
                do: fail(b, "E8101", "invalid or private interface bound")

              args =
                Enum.map(
                  b.fields.args,
                  &Ternlo.Checker.Symbols.type(%{t | vars: sig.generic}, &1)
                )

              {{"#constraint", [b.fields.var | args]}, dispatch(key, m.fields.name.text)}
            end
          end

        if Enum.uniq_by(witnesses, fn {{"#constraint", [v | _]}, m} -> {v, m} end) != witnesses,
          do: fail(f.name, "E8101", "repeated interface bound")

        t = put_in(t, [:functions, name, :witnesses], witnesses)

        if Map.has_key?(f, :contract) do
          method = dispatch(f.contract.fields.name.text, f.method)
          expected = t.functions[method]
          owner = f.owner.fields.name.text
          receiver = if sig.generic == [], do: owner, else: {owner, sig.generic}
          actual = [sig.result | sig.args]

          args =
            Enum.map(
              f.contract.fields.args,
              &Ternlo.Checker.Symbols.type(%{t | vars: sig.generic}, &1)
            )

          bindings = Map.new(Enum.zip(expected.generic, [receiver | args]))
          required = Enum.map([expected.result | expected.args], &replace(&1, bindings))

          if actual != required or (expected.pure and not sig.pure),
            do: fail(f.name, "E8102", "method signature or purity mismatch")

          if t.implementations[{owner, method}],
            do: fail(f.name, "E8102", "overlapping implementations")

          put_in(t, [:implementations, {owner, method}], {name, args})
        else
          t
        end

      _, t ->
        t
    end)
  end

  # Resolve the receiver after inference. Forward the enclosing dictionary
  # for a rigid variable, or reference the owner's implementation directly.
  def resolve_calls(table, s, sig) do
    pending =
      for {at, reqs} <- s.calls, {req, index} <- Enum.with_index(reqs), do: {at, index, req}

    {selected, s} = solve(pending, %{}, table, s, sig)

    dispatch =
      Enum.reduce(s.calls, table.dispatch, fn {at, reqs}, acc ->
        Map.put(
          acc,
          at.start,
          Enum.with_index(reqs, fn _, i -> Map.fetch!(selected, {at.start, i}) end)
        )
      end)

    {%{table | dispatch: dispatch}, s}
  end

  # A bound can determine another call's receiver. Process known owners
  # first, retaining the declared dictionary order at each call site.
  defp solve([], selected, _, s, _), do: {selected, s}

  defp solve(pending, selected, table, s, sig) do
    {ready, later} =
      Enum.split_with(pending, fn {_, _, {{"#constraint", [v | _]}, _}} ->
        not is_reference(resolve(v, s.subs))
      end)

    if ready == [] do
      {at, _, _} = hd(later)
      fail(at, "E8103", "ambiguous interface receiver, annotate the calling expression")
    end

    {found, s} =
      Enum.reduce(ready, {selected, s}, fn {at, index, requirement}, {acc, state} ->
        {constraint, method} = requirement
        ss = state
        {"#constraint", [type | _]} = resolve(constraint, ss.subs)

        forward =
          Enum.find_index(sig.witnesses, fn {{"#constraint", [v | _]}, m} ->
            v == type and m == method
          end)

        {arg, state} =
          if forward do
            {expected, _} = Enum.at(sig.witnesses, forward)
            {forward, unify(ss, expected, constraint, at)}
          else
            {impl, params} =
              table.implementations[{base(type), method}] ||
                fail(
                  at,
                  "E8103",
                  "missing interface implementation or bound for #{show(type)} (#{String.replace_prefix(method, "$dispatch$", "")})"
                )

            target = table.functions[impl]
            vars = if is_tuple(type), do: elem(type, 1), else: []
            bindings = Map.new(Enum.zip(target.generic, vars))
            expected = {"#constraint", [type | Enum.map(params, &replace(&1, bindings))]}
            {{impl, length(target.args)}, unify(ss, expected, constraint, at)}
          end

        {Map.put(acc, {at.start, index}, arg), state}
      end)

    solve(later, found, table, s, sig)
  end
end
