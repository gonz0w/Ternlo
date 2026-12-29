defmodule Ternlo.Actors do
  @moduledoc "Compile concrete actor handlers as checked functions and normalize runtime operations."
  import Ternlo.Checker.Types
  alias Ternlo.{Node, Checker.Symbols}

  def expand(tree) do
    items =
      Enum.flat_map(tree.fields.items, fn
        %{kind: :persistent, fields: a} = item ->
          state = parameter(a.state, a.type)
          event = parameter(a.event, a.payload)
          init = callback(item, a.name, "init", [], a.type, a.initial)
          reduce = callback(item, a.name, "apply", [state, event], a.type, a.body)
          [item, init, reduce | adapters(item, tree.fields.imported)]

        %{kind: :actor, fields: a} = item ->
          state = %{item | kind: :parameter, fields: %{name: a.state, type: a.type, default: nil}}
          init = callback(item, a.name, "init", [], a.type, a.initial)

          handlers =
            for %{fields: h} = handler <- a.handlers do
              params = [state | h.params]
              body = tail(h.body, a.type, h.output)
              types = if h.output, do: [h.output, a.type], else: [a.type]
              output = %{handler | kind: :transition_type, fields: %{types: types}}
              callback(handler, a.name, h.name.text, params, output, body)
            end

          [item, init | handlers]

        other ->
          [other]
      end)

    put_in(tree.fields.items, Enum.map(items, &normalize/1))
  end

  defp parameter(token, type) do
    %Node{
      kind: :parameter,
      start: token.start,
      stop: token.stop,
      fields: %{name: token, type: type, default: nil}
    }
  end

  defp type(token, name, args) do
    %Node{
      kind: :type,
      start: token.start,
      stop: token.stop,
      fields: %{name: %{token | text: name}, path: [], args: args}
    }
  end

  # Anchor generated bindings at distinct declaration tokens. The IR uses
  # source offsets as local variable identities, including in generated code.
  defp adapters(%{fields: a} = item, imported) do
    every = Ternlo.Literal.value(a.interval)

    unless every in 1..1_000_000,
      do: fail(a.interval, "E5006", "snapshot interval must be 1..1000000")

    int = type(a.name, "Int", [])
    pair = fn value -> type(a.name, "#tuple", [int, value]) end
    checkpoint = type(a.name, "Option", [pair.(a.type)])
    events = type(a.name, "List", [pair.(a.payload)])

    recovery = [{"base", checkpoint}, {"events", events}, {"head", int}]
    outcome = type(a.name, "Option", [a.type])
    trace = type(a.name, "List", [pair.(type(a.name, "String", []))])

    for {op, token, spec, result} <- [
          {:recover, a.name, recovery, outcome},
          {:recover_trace, a.event, recovery, type(a.name, "#tuple", [outcome, trace])},
          {:snapshot, a.interval, [{"version", int}, {"value", a.type}], checkpoint}
        ] do
      params =
        Enum.zip_with(spec, [a.state, a.event, a.interval], fn {name, t}, at ->
          parameter(%{at | text: name, kind: :name}, t)
        end)

      args =
        Enum.map(params, fn p -> %{p | kind: :reference, fields: %{token: p.fields.name}} end)

      body = %Node{
        kind: :runtime,
        start: token.start,
        stop: token.stop,
        fields: %{
          op: op,
          key: {a.name.text, every},
          args: args,
          signature: {Enum.map(params, & &1.fields.type), result}
        }
      }

      adapter = callback(item, a.name, Atom.to_string(op), params, result, body)
      name = Macro.underscore(a.name.text) <> "_" <> Atom.to_string(op)
      if MapSet.member?(imported, name), do: Symbols.duplicate(%{token | text: name})

      %{
        adapter
        | fields: %{
            adapter.fields
            | name: %{token | text: name, kind: :name},
              public: a.public,
              callback: false
          }
      }
    end
  end

  defp callback(node, actor, label, params, type, body) do
    name = %{node.fields.name | text: "$" <> actor.text <> "$" <> label}

    %{
      node
      | kind: :function,
        fields: %{
          name: name,
          params: params,
          output: type,
          body: body,
          pure: true,
          error: nil,
          attributes: [],
          public: false,
          generics: [],
          callback: true
        }
    }
  end

  # Only terminal transitions can commit a state change. All branches need one.
  defp tail(%{kind: :block, fields: %{items: [_ | _] = xs}} = n, t, r),
    do: put_in(n.fields.items, List.update_at(xs, -1, &tail(&1, t, r)))

  defp tail(%{kind: :if, fields: %{else: e}} = n, t, r) when not is_nil(e) do
    n
    |> update_in([Access.key(:fields), :then], &tail(&1, t, r))
    |> update_in([Access.key(:fields), :else], &tail(&1, t, r))
  end

  defp tail(%{kind: :match} = n, t, r),
    do:
      update_in(n.fields.arms, fn arms ->
        Enum.map(arms, fn arm -> update_in(arm.fields.body, &tail(&1, t, r)) end)
      end)

  defp tail(
         %{
           kind: :call,
           fields: %{target: %{kind: :reference, fields: %{token: name}}, args: args}
         } = n,
         t,
         r
       ) do
    case {name.text, r, args} do
      {"next", nil, [_]} -> runtime(n, :next, args, [t])
      {"reply", out, [_, _]} when not is_nil(out) -> runtime(n, :reply, args, [out, t])
      _ -> bad_tail(n)
    end
  end

  defp tail(n, _, _), do: bad_tail(n)
  defp bad_tail(n), do: fail(n, "E5001", "on must end in next(state), ask in reply(value, state)")

  defp runtime(n, op, args, key),
    do: %{n | kind: :runtime, fields: %{op: op, args: args, key: key}}

  defp normalize(
         %Node{
           kind: :call,
           fields: %{target: %{kind: :member, fields: %{receiver: recv, name: name}}, args: args}
         } = n
       ) do
    case {name.text, recv, args} do
      {"after_ms", %{kind: :reference, fields: %{token: %{text: "Deadline"}}}, _} ->
        runtime(n, :deadline, normalize(args), nil)

      {"start", _,
       [%{kind: :call, fields: %{target: %{kind: :reference, fields: %{token: tok}}, args: []}}]} ->
        runtime(n, :start, [normalize(recv)], tok.text)

      {"resolve", _, [%{kind: :reference, fields: %{token: tok}}]} ->
        runtime(n, :resolve, [normalize(recv)], tok.text)

      {op, _,
       [
         %{
           kind: :call,
           fields: %{target: %{kind: :reference, fields: %{token: msg}}, args: payload}
         }
         | rest
       ]}
      when op in ["send", "ask"] ->
        if length(rest) != if(op == "ask", do: 1, else: 0),
          do: fail(n, "E5003", "ask requires a message and a deadline, send only a message")

        runtime(
          n,
          if(op == "ask", do: :ask, else: :send),
          normalize([recv | payload ++ rest]),
          msg.text
        )

      {op, _, _} when op in ["send", "ask", "resolve", "start"] ->
        fail(n, "E5002", "invalid actor operation")

      {"put_reading", _, _} ->
        runtime(n, :put_reading, normalize([recv | args]), nil)

      {"get_reading", _, _} ->
        runtime(n, :get_reading, normalize([recv | args]), nil)

      {"read_all", _, _} ->
        runtime(n, :read_all, normalize([recv | args]), nil)

      {"call", _, _} ->
        runtime(n, :package_call, normalize([recv | args]), nil)

      {"line", _, _} ->
        runtime(n, :line, normalize([recv | args]), nil)

      {"close", _, _} ->
        runtime(n, :close, normalize([recv | args]), nil)

      _ ->
        descend(n)
    end
  end

  defp normalize(%Node{} = n), do: descend(n)
  defp normalize(xs) when is_list(xs), do: Enum.map(xs, &normalize/1)
  defp normalize(x), do: x
  defp descend(n), do: %{n | fields: Map.new(n.fields, fn {k, v} -> {k, normalize(v)} end)}

  def register(table, items, module) do
    for %{kind: :persistent, fields: a} <- items, a.initial != nil do
      checked_type(a.type, table)
      checked_type(a.payload, table)
    end

    actors =
      for %{kind: :actor, fields: a} <- items, into: %{} do
        if a.type, do: check_data(Symbols.type(table, a.type), a.type, table, MapSet.new())
        unique(a.handlers)

        messages =
          for %{fields: h} <- a.handlers, into: %{} do
            params =
              for p <- h.params do
                if is_nil(p.fields.type) or p.fields.default != nil,
                  do: fail(p, "E5002", "message parameters need explicit types and no defaults")

                checked_type(p.fields.type, table)
              end

            result = if h.output, do: checked_type(h.output, table)
            {h.name.text, {params, result}}
          end

        {a.name.text, messages}
      end

    trees =
      for %{kind: :supervisor, fields: f} <- items, into: %{} do
        unique(f.settings)
        unique(f.children)
        if length(f.children) > 16, do: fail(f.name, "E5004", "too many supervised children")
        policy = policy(f.settings, f.name)

        children =
          for %{fields: child} <- f.children do
            type = Symbols.type(table, child.type)

            unless Map.has_key?(actors, type) and
                     match?(
                       %{
                         kind: :call,
                         fields: %{
                           target: %{kind: :reference, fields: %{token: %{text: ^type}}},
                           args: []
                         }
                       },
                       child.init
                     ),
                   do: fail(child.name, "E5004", "expected matching actor initializer")

            {child.name.text, type}
          end

        specs =
          for {id, type} <- children do
            {path, [actor]} = Enum.split(String.split(type, "."), -1)
            mod = if path == [], do: module, else: Enum.join(path, ".")
            {id, mod, actor}
          end

        {f.name.text, {Map.new(children), {policy, specs}}}
      end

    Map.merge(table, %{actors: actors, trees: trees})
  end

  defp unique(nodes) do
    Enum.reduce(nodes, MapSet.new(), fn n, seen ->
      tok = n.fields.name
      if MapSet.member?(seen, tok.text), do: Symbols.duplicate(tok)
      MapSet.put(seen, tok.text)
    end)
  end

  defp policy(settings, at) do
    opts =
      Map.new(settings, fn %{fields: f} ->
        v = f.value

        val =
          case {f.name.text, v.kind, v.text} do
            {"strategy", :type, "OneForOne"} -> :one_for_one
            {"strategy", :type, "OneForAll"} -> :one_for_all
            {"strategy", :type, "RestForOne"} -> :rest_for_one
            {k, :int, _} when k in ["capacity", "max_restarts"] -> Ternlo.Literal.value(v)
            {"within", :duration, s} -> duration(s)
            {"shutdown", :duration, s} -> duration(s)
            _ -> fail(v, "E5004", "unknown supervisor setting or invalid policy value")
          end

        {f.name.text, val}
      end)

    strategy = opts["strategy"]
    max = opts["max_restarts"]
    period = opts["within"]
    capacity = opts["capacity"]
    shutdown = opts["shutdown"] || 1000

    unless not is_nil(strategy) and max in 0..10 and capacity in 1..1024 and period in 1000..60000 and
             rem(period, 1000) == 0 and shutdown in 1..5000,
           do:
             fail(
               at,
               "E5004",
               "require strategy, max_restarts 0..10, within 1s..60s, capacity 1..1024 and shutdown 1ms..5s"
             )

    {strategy, max, div(period, 1000), capacity, shutdown}
  end

  defp duration(s) do
    {n, unit} = Integer.parse(s)
    if unit == "ms", do: n, else: n * 1000
  end

  defp checked_type(node, table) do
    t = Symbols.type(table, node)
    check_data(t, node, table, MapSet.new())
    t
  end

  def check_data(t, node, table, seen) do
    k = base(t)
    if is_tuple(t), do: Enum.each(elem(t, 1), &check_data(&1, node, table, seen))

    cond do
      k in Map.get(table, :bounds, []) ->
        :ok

      k == "#tuple" or
        k in ~w(Int Float Decimal String Unit Bool Bytes List Map Set Vector Option CallError) or
          Map.has_key?(table.refinements, k) ->
        :ok

      MapSet.member?(seen, k) ->
        :ok

      Map.has_key?(table.records, k) or (Map.has_key?(table.variants, k) and k != "Result") ->
        fields = Map.values(Map.get(table.records, k, %{}))
        payload = Enum.flat_map(Map.get(table.variants, k, []), &elem(&1, 1))

        Enum.each(
          specialize(table, t, fields ++ payload),
          &check_data(&1, node, table, MapSet.put(seen, k))
        )

      true ->
        fail(node, "E5005", "actor boundaries require transferable data")
    end
  end

  def signature(table, op, key, {"Remote", [actor]}, n) when op in [:ask, :send],
    do: signature(table, op, key, actor, n)

  def signature(table, op, key, owner, n) do
    {params, result} =
      case {op, owner} do
        {:start, "SupervisorGrant"} ->
          unless table.trees[key], do: fail(n, "E5004", "unknown supervisor")
          {[], key}

        {:resolve, tree} ->
          {children, _} = table.trees[tree] || fail(n, "E5004", "expected supervisor handle")
          {[], children[key] || fail(n, "E5004", "unknown child")}

        {:close, tree} when is_map_key(table.trees, tree) ->
          {[], "Unit"}

        {:put_reading, kind} when kind in ["ReadingRepo", "RemoteReadings"] ->
          {["Int", "Int", "Deadline"], "Int"}

        {:get_reading, kind} when kind in ["ReadingRepo", "RemoteReadings"] ->
          {["Int", "Deadline"], {"Option", ["Int"]}}

        {:package_call, "Packages"} ->
          {["String", "Int", "Deadline"], "Int"}

        {:line, "Output"} ->
          {["String"], "Unit"}

        {:ask, "RemoteClassifier"} when key == "Classify" ->
          {["Int", "Int", "Int", "Deadline"], "Bool"}

        {mode, actor} when mode in [:send, :ask] ->
          {args, out} =
            get_in(table.actors, [actor, key]) ||
              fail(n, "E5002", "message #{key} is not in the actor protocol")

          if (mode == :ask and is_nil(out)) or (mode == :send and not is_nil(out)),
            do: fail(n, "E5002", "wrong message mode")

          if out, do: {args ++ ["Deadline"], out}, else: {args, "Unit"}

        _ ->
          fail(n, "E5002", "invalid operation for #{show(owner)}")
      end

    error =
      if owner == "RemoteClassifier" or op in [:put_reading, :get_reading],
        do: "ServiceError",
        else: "CallError"

    {params, {"Result", [result, error]}}
  end
end
