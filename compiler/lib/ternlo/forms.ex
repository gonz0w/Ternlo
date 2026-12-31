defmodule Ternlo.Forms do
  @moduledoc """
  Translate typed instructions to Erlang abstract forms. Symbol placeholders
  become atoms only inside the disposable OTP compiler worker.
  """
  @operators %{
    "+" => :+,
    "-" => :-,
    "*" => :*,
    "/" => :div,
    "%" => :rem,
    "!" => :not,
    "==" => :"=:=",
    "!=" => :"=/=",
    "<" => :<,
    "<=" => :"=<",
    ">" => :>,
    ">=" => :>=,
    "&&" => :andalso,
    "||" => :orelse
  }

  def module(ir) do
    exports =
      for f <- ir.functions, f.public or f.callback, do: {symbol(f.name), length(f.params)}

    starts =
      for %{name: name, persistent: policy} <- ir.public_types do
        entry = symbol("$" <> name <> "$start_link")
        params = Enum.map(1..3, &var(1, &1))

        body =
          library(
            1,
            :ternlo_persistent,
            :start_link,
            callbacks(1, name, policy.snapshot_every) ++ params
          )

        {{entry, 3}, {:function, 1, entry, 3, [clause(1, params, body)]}}
      end

    {extra, adapters} = Enum.unzip(starts)

    [
      {:attribute, 1, :file, {String.to_charlist(ir.name <> ".ternlo"), 1}},
      {:attribute, 1, :module, symbol(ir.name)},
      {:attribute, 1, :compile, :no_auto_import},
      {:attribute, 1, :export, exports ++ extra}
      | inline_attributes(ir.functions) ++ adapters ++ Enum.flat_map(ir.functions, &functions/1)
    ]
  end

  # Delegate argument evaluation and variable hygiene to OTP. Limit expansion
  # to leaf predicates and small generated reducers outside debugging.
  defp inline_attributes(functions) do
    predicates =
      for %{
            public: false,
            callback: false,
            pure: true,
            result: "Bool",
            test: false,
            params: params,
            body: body,
            name: name
          } <- functions,
          length(params) <= 4,
          small_predicate?(body, 4),
          do: {symbol(name), length(params)}

    # Only direct calls in replay are candidates. OTP keeps the exported
    # callback used by tracing and live actors. Bound duplication by the
    # serialized size of the emitted body, including literals.
    reducers =
      for %{name: "$" <> _ = name, callback: true, pure: true, params: [_, _], body: body} <-
            functions,
          String.ends_with?(name, "$apply"),
          :erlang.external_size(emit(body)) <= 4096,
          do: {symbol(name), 2}

    candidates = predicates ++ reducers

    if candidates == [] or Enum.any?(functions, &Map.has_key?(&1, :breakpoint)),
      do: [],
      else: [{:attribute, 1, :compile, {:inline, candidates}}]
  end

  # Lowering introduces temporaries even for a single arithmetic comparison.
  defp small_predicate?(
         %{
           op: :block,
           args: [%{op: :bind, args: {%{op: :local, args: %{name: nil}}, value}}, result]
         },
         depth
       )
       when depth > 0 do
    small_predicate?(value, depth - 1) and small_predicate?(result, depth - 1)
  end

  defp small_predicate?(%{op: :block, args: [expr]}, depth), do: small_predicate?(expr, depth)

  defp small_predicate?(%{op: :operator, args: {op, left, right}}, depth)
       when depth > 0 and op in ["&&", "||", "==", "!=", ">=", "<=", "<", ">", "+", "-"] do
    small_predicate?(left, depth - 1) and small_predicate?(right, depth - 1)
  end

  defp small_predicate?(%{op: op, type: t}, _)
       when op in [:literal, :local] and t in ["Int", "Bool"], do: true

  defp small_predicate?(_, _), do: false

  defp callbacks(l, name, every) do
    prefix = "$" <> name <> "$"

    [
      {:fun, l, {:function, symbol(prefix <> "init"), 0}},
      {:fun, l, {:function, symbol(prefix <> "apply"), 2}},
      {:integer, l, every}
    ]
  end

  defp symbol(name), do: {:ternlo_symbol, name}
  defp var(l, id), do: {:var, l, symbol("V#{id}")}
  defp atom(l, x), do: {:atom, l, x}
  defp any(l), do: {:var, l, :_}
  defp clause(l, patterns, body), do: {:clause, l, patterns, [], [body]}
  defp remote(l, name, args), do: {:call, l, {:remote, l, atom(l, :erlang), atom(l, name)}, args}

  # Specialize only ordinary generated recovery adapters. Instrumented
  # functions and the traced API retain the runtime path.
  defp functions(%{body: %{op: :runtime, args: {{:recover, {actor, every}}, _}}} = f)
       when not is_map_key(f, :breakpoint) do
    l = f.line
    prefix = "$" <> actor <> "$"
    loop = symbol(prefix <> "replay")
    init = {:call, l, atom(l, symbol(prefix <> "init")), []}
    [n, state, rows, head, next, event, tail] = Enum.map(1..7, &var(l, &1))
    zero = {:integer, l, 0}
    none = atom(l, :none)
    reject = fn arity -> clause(l, List.duplicate(any(l), arity), none) end
    start = fn pos, value -> {:call, l, atom(l, loop), [pos, value, rows, head]} end
    checkpoint = {:tuple, l, [atom(l, :some), {:tuple, l, [n, state]}]}
    valid_head = [remote(l, :is_integer, [head]), {:op, l, :>=, head, zero}]

    valid_checkpoint =
      valid_head ++
        [
          remote(l, :is_integer, [n]),
          {:op, l, :>, n, zero},
          {:op, l, :"=<", n, head},
          {:op, l, :"=:=", {:op, l, :rem, n, {:integer, l, every}}, zero}
        ]

    adapter =
      {:function, l, symbol(f.name), 3,
       [
         {:clause, l, [none, rows, head], [valid_head], [start.(zero, init)]},
         {:clause, l, [checkpoint, rows, head], [valid_checkpoint], [start.(n, state)]},
         reject.(3)
       ]}

    row = {:cons, l, {:tuple, l, [next, event]}, tail}

    guards = [
      {:op, l, :"=:=", next, {:op, l, :+, n, {:integer, l, 1}}},
      {:op, l, :"=<", next, head}
    ]

    updated = {:call, l, atom(l, symbol(prefix <> "apply")), [state, event]}
    advance = {:call, l, atom(l, loop), [next, updated, tail, head]}
    result = {:tuple, l, [atom(l, :some), state]}

    replay =
      {:function, l, loop, 4,
       [
         clause(l, [head, state, {nil, l}, head], result),
         {:clause, l, [n, state, row, head], [guards], [advance]},
         reject.(4)
       ]}

    [adapter, replay]
  end

  defp functions(f), do: [function(f)]

  defp function(f) do
    l = f.line
    body = if Map.has_key?(f, :breakpoint), do: debug_body(f.body, f), else: emit(f.body)
    # Only the private propagation tag exits this named fallible function.
    # Arithmetic faults and unrelated throws retain their OTP behavior.
    body =
      if f.fallible do
        reason = var(l, "Returned")
        tag = {:tuple, l, [atom(l, :ternlo_return), reason]}
        caught = {:tuple, l, [atom(l, :throw), tag, any(l)]}
        {:try, l, [body], [], [clause(l, [caught], {:tuple, l, [atom(l, :error), reason]})], []}
      else
        body
      end

    params = Enum.map(f.params, &emit/1)

    {:function, l, symbol(f.name), length(params), [clause(l, params, body)]}
  end

  # Instrument only the selected function's outer statement list.
  defp debug_body(%{op: :success, args: body} = op, f),
    do: emit(%{op | args: {:debug_forms, debug_body(body, f)}})

  defp debug_body(%{op: :block, args: [_ | _] = items}, f) do
    l = f.line
    ref = var(l, "DebugInvocation")

    {steps, _} =
      Enum.map_reduce(items, f.params, fn item, bindings ->
        point = debug_point(f, item.line, bindings, ref, false)

        next =
          case item do
            %{op: :bind, args: {%{op: :local} = local, _}} -> [local | bindings]
            _ -> bindings
          end

        {[point, emit(item)], next}
      end)

    {:block, l,
     [
       {:match, l, ref, remote(l, :make_ref, [])},
       debug_point(f, l, f.params, ref, true) | List.flatten(steps)
     ]}
  end

  defp debug_body(op, f),
    do: {:block, f.line, [debug_point(f, f.line, f.params, atom(f.line, :none), true), emit(op)]}

  defp debug_point(f, l, bindings, ref, entry) do
    values =
      for p <- bindings,
          p.type in ["Int", "Bool", "Byte", "Float"],
          do: {:tuple, l, [:erl_parse.abstract(p.args.name, l), emit(p)]}

    library(l, :ternlo_debug, :point, [
      :erl_parse.abstract(f.breakpoint, l),
      :erl_parse.abstract(f.name, l),
      {:integer, l, l},
      list(l, values),
      ref,
      atom(l, entry)
    ])
  end

  defp emit({:debug_forms, form}), do: form

  defp emit(%{op: op, line: l, span: {first, last}, args: a}) do
    id = "#{first}_#{last}"

    case op do
      :literal ->
        :erl_parse.abstract(a, l)

      :local ->
        var(l, a.id)

      :wildcard ->
        any(l)

      :unary ->
        {operator, value} = a
        {:op, l, Map.fetch!(@operators, operator), emit(value)}

      :operator ->
        {operator, left, right} = a

        op =
          case {operator, left.type} do
            {"/", "Float"} -> :/
            {"==", "Float"} -> :==
            {"!=", "Float"} -> :"/="
            _ -> Map.fetch!(@operators, operator)
          end

        {:op, l, op, emit(left), emit(right)}

      :call ->
        {name, args, _tail} = a

        target =
          case split(name) do
            {nil, n} -> atom(l, symbol(n))
            {mod, n} -> {:remote, l, atom(l, symbol(mod)), atom(l, symbol(n))}
          end

        {:call, l, target, Enum.map(args, &emit/1)}

      :function_ref ->
        {name, arity} = a

        case split(name) do
          {nil, n} ->
            {:fun, l, {:function, symbol(n), arity}}

          {mod, n} ->
            {:fun, l, {:function, atom(l, symbol(mod)), atom(l, symbol(n)), {:integer, l, arity}}}
        end

      :invoke ->
        [target | args] = Enum.map(a, &emit/1)
        {:call, l, target, args}

      :lambda ->
        {params, body} = a
        {:fun, l, {:clauses, [clause(l, Enum.map(params, &emit/1), emit(body))]}}

      :tuple ->
        {:tuple, l, Enum.map(a, &emit/1)}

      :cons ->
        [tail | head] = Enum.reverse(a)
        Enum.reduce(head, emit(tail), fn x, xs -> {:cons, l, emit(x), xs} end)

      :map ->
        {:map, l,
         for([k, v] <- Enum.chunk_every(a, 2), do: {:map_field_assoc, l, emit(k), emit(v)})}

      :set ->
        library(l, :maps, :from_keys, [list(l, Enum.map(a, &emit/1)), atom(l, true)])

      :loop ->
        {pattern, source, body} = a

        callback =
          {:fun, l,
           {:clauses, [clause(l, [emit(pattern)], catch_loop(l, :continue, emit(body)))]}}

        each = library(l, :lists, :foreach, [callback, sequence(source)])
        catch_loop(l, :break, {:block, l, [each, atom(l, :unit)]})

      k when k in [:break, :continue] ->
        remote(l, :throw, [atom(l, k)])

      :list ->
        list(l, Enum.map(a, &emit/1))

      :interpolate ->
        parts =
          Enum.map(a, fn part ->
            case part.type do
              "String" -> emit(part)
              "Int" -> remote(l, :integer_to_binary, [emit(part)])
              "Bool" -> remote(l, :atom_to_binary, [emit(part), atom(l, :utf8)])
            end
          end)

        remote(l, :iolist_to_binary, [list(l, parts)])

      :comprehension ->
        {p, source, guard, body} = a
        tests = if guard, do: [branch(l, emit(guard), atom(l, true), atom(l, false))], else: []
        {:lc, l, emit(body), [{:generate, l, emit(p), sequence(source)} | tests]}

      :parse ->
        {input, {base, lo, hi}} = a
        x = var(l, "Input#{id}")
        size = var(l, "Measure#{id}")

        measure =
          if base == "Int",
            do: x,
            else: remote(l, :length, [library(l, :unicode, :characters_to_list, [x])])

        check =
          {:op, l, :andalso, {:op, l, :>=, size, {:integer, l, lo}},
           {:op, l, :"=<", size, {:integer, l, hi}}}

        {:block, l,
         [
           {:match, l, x, emit(input)},
           {:match, l, size, measure},
           branch(l, check, {:tuple, l, [atom(l, :some), x]}, atom(l, :none))
         ]}

      :using ->
        {grant, lease, body} = a
        # A loop exit is a successful lease return. Let cleanup run before
        # resuming the exit so release errors can propagate normally.
        controls =
          for k <- [:break, :continue] do
            pattern = {:tuple, l, [atom(l, :throw), atom(l, k), any(l)]}
            clause(l, [pattern], atom(l, k))
          end

        wrapped = {:try, l, [{:tuple, l, [emit(body)]}], [], controls, []}
        callback = {:fun, l, {:clauses, [clause(l, [emit(lease)], wrapped)]}}
        result = library(l, :ternlo_resource, :using, [emit(grant), callback])
        value = var(l, "LeaseResult#{id}")

        {:case, l, result,
         [
           clause(l, [{:tuple, l, [value]}], value),
           clause(l, [value], remote(l, :throw, [value]))
         ]}

      :runtime ->
        {{operation, key}, values} = a
        args = Enum.map(values, &emit/1)

        case {operation, args} do
          {op, _} when op in [:put_reading, :get_reading] ->
            adapter = if hd(values).type == "ReadingRepo", do: :ternlo_pg, else: :ternlo_remote
            library(l, adapter, op, args)

          {:read_all, _} ->
            library(l, :ternlo_resource, :read_all, args)

          {:package_call, _} ->
            library(l, :ternlo_worker, :call, args)

          {op, [base, events, head]} when op in [:recover, :recover_trace] ->
            {name, every} = key

            library(
              l,
              :ternlo_persistent,
              op,
              callbacks(l, name, every) ++ [base, events, head]
            )

          {:snapshot, [version, state]} ->
            {_, every} = key
            library(l, :ternlo_persistent, :snapshot, [{:integer, l, every}, version, state])

          {:next, [state]} ->
            {:tuple, l, [atom(l, :next), state]}

          {:reply, [reply, state]} ->
            {:tuple, l, [atom(l, :reply), reply, state]}

          {:peer_ask, [peer | rest]} ->
            {payload, [deadline]} = Enum.split(rest, -1)
            {:call, l, peer, [:erl_parse.abstract(key, l), list(l, payload), deadline]}

          {:peer_send, [peer | payload]} ->
            {:call, l, peer, [:erl_parse.abstract(key, l), list(l, payload), atom(l, :publish)]}

          {:remote_ask, xs} ->
            library(l, :ternlo_mature, :ask, xs)

          {:ask, [client | rest]} ->
            {payload, [deadline]} = Enum.split(rest, -1)

            library(l, :ternlo_rt, :ask, [
              client,
              :erl_parse.abstract(key, l),
              list(l, payload),
              deadline
            ])

          {:send, [client | payload]} ->
            library(l, :ternlo_rt, :publish, [
              client,
              :erl_parse.abstract(key, l),
              list(l, payload)
            ])

          {:start, [grant]} ->
            {policy, children} = key

            specs =
              for {id, mod, actor} <- children do
                {:tuple, l,
                 [:erl_parse.abstract(id, l), atom(l, symbol(mod)), :erl_parse.abstract(actor, l)]}
              end

            spec = {:tuple, l, [:erl_parse.abstract(policy, l), list(l, specs)]}
            library(l, :ternlo_rt, :start, [grant, spec])

          {:resolve, [receiver]} ->
            library(l, :ternlo_rt, :resolve, [receiver, :erl_parse.abstract(key, l)])

          _ ->
            library(l, :ternlo_rt, operation, args)
        end

      :builtin ->
        {name, args} = a
        builtin(l, id, name, Enum.map(args, &emit/1))

      :field ->
        {receiver, index} = a
        remote(l, :element, [{:integer, l, index}, emit(receiver)])

      :variant ->
        {name, args} = a

        tag =
          case elem(split(name), 1) do
            "Ok" -> :ok
            "Err" -> :error
            "Some" -> :some
            "None" -> :none
            other -> symbol(other)
          end

        if args == [],
          do: atom(l, tag),
          else: {:tuple, l, [atom(l, tag) | Enum.map(args, &emit/1)]}

      :record ->
        {name, fields} = a
        {:tuple, l, [atom(l, symbol(elem(split(name), 1))) | Enum.map(fields, &emit/1)]}

      :binary ->
        parts =
          Enum.map(a, fn {value, size, flags} ->
            size =
              case size do
                :rest -> :default
                {:local, binding} -> var(l, binding)
                bits -> {:integer, l, bits}
              end

            {:bin_element, value.line, emit(value), size, flags}
          end)

        {:bin, l, parts}

      :bind ->
        {pat, value} = a
        {:block, l, [{:match, l, emit(pat), emit(value)}, atom(l, :unit)]}

      :block ->
        if a == [], do: atom(l, :unit), else: {:block, l, Enum.map(a, &emit/1)}

      :branch ->
        {test, yes, no} = a
        branch(l, emit(test), emit(yes), emit(no))

      :match ->
        {value, arms} = a
        subject = var(l, "Subject#{id}")
        {:block, l, [{:match, l, subject, emit(value)}, cases(subject, arms)]}

      :success ->
        {:tuple, l, [atom(l, :ok), emit(a)]}

      :propagate ->
        value = var(l, "Value#{id}")
        err = var(l, "Error#{id}")

        {:case, l, emit(a),
         [
           clause(l, [{:tuple, l, [atom(l, :ok), value]}], value),
           clause(
             l,
             [{:tuple, l, [atom(l, :error), err]}],
             remote(l, :throw, [{:tuple, l, [atom(l, :ternlo_return), err]}])
           )
         ]}
    end
  end

  defp split(name) do
    case Enum.split(String.split(name, "."), -1) do
      {[], [n]} -> {nil, n}
      {path, [n]} -> {Enum.join(path, "."), n}
    end
  end

  defp list(l, values),
    do: Enum.reduce(Enum.reverse(values), {nil, l}, fn x, xs -> {:cons, l, x, xs} end)

  defp library(l, m, f, args), do: {:call, l, {:remote, l, atom(l, m), atom(l, f)}, args}

  defp sequence(%{type: {"Vector", _}, line: l} = source),
    do: remote(l, :tuple_to_list, [emit(source)])

  defp sequence(source), do: emit(source)

  defp catch_loop(l, k, body) do
    caught = {:tuple, l, [atom(l, :throw), atom(l, k), any(l)]}
    {:try, l, [body], [], [clause(l, [caught], atom(l, :unit))], []}
  end

  defp builtin(l, id, name, args) do
    case {name, args} do
      {"std.sql." <> query, [repo | rest]} ->
        {params, [deadline]} = Enum.split(rest, -1)

        library(l, :ternlo_db, :query, [
          repo,
          :erl_parse.abstract(query, l),
          list(l, params),
          deadline
        ])

      {"std.db.transaction", xs} ->
        library(l, :ternlo_db, :transaction, xs)

      {"std.cluster.classifier", xs} ->
        library(l, :ternlo_mature, :cluster_classifier, xs)

      {"std.task.parallel", xs} ->
        library(l, :ternlo_parallel, :run, xs)

      {"std.task.all", xs} ->
        library(l, :ternlo_mature, :task_all, xs)

      {"std.task.await", xs} ->
        library(l, :ternlo_mature, :task_await, xs)

      {"std.task.retry", xs} ->
        library(l, :ternlo_mature, :task_retry, xs)

      {"std.assert.property", xs} ->
        library(l, :ternlo_mature, :assert_property, xs)

      {"std.assert.schedules", xs} ->
        library(l, :ternlo_mature, :assert_schedules, xs)

      {"std.list.take", xs} ->
        library(l, :ternlo_mature, :list_take, xs)

      {"std.list.drop", xs} ->
        library(l, :ternlo_mature, :list_drop, xs)

      {"std.list.any", xs} ->
        library(l, :ternlo_mature, :list_any, xs)

      {"std.list.all", xs} ->
        library(l, :ternlo_mature, :list_all, xs)

      {"std.list.zip", xs} ->
        library(l, :ternlo_mature, :list_zip, xs)

      {"std.cluster.classify", xs} ->
        library(l, :ternlo_mesh, :classify, xs)

      {"std.http.request", xs} ->
        library(l, :ternlo_client, :request, xs)

      {"std.json." <> op, xs} ->
        name =
          Map.fetch!(
            %{
              "encode" => :encode,
              "decode" => :decode,
              "integer" => :integer,
              "object" => :object,
              "array" => :array,
              "boolean" => :boolean,
              "string" => :string
            },
            op
          )

        library(l, :ternlo_json, name, xs)

      {"std.decimal." <> op, xs} when op in ["+", "-", "*", "neg", "scale", "divide"] ->
        name =
          Map.fetch!(
            %{
              "+" => :add,
              "-" => :sub,
              "*" => :mul,
              "neg" => :neg,
              "scale" => :scale,
              "divide" => :divide
            },
            op
          )

        library(l, :ternlo_decimal, name, xs)

      {"std.decimal.assert", xs} ->
        branch(
          l,
          library(l, :ternlo_decimal, :equal, xs),
          atom(l, :unit),
          remote(l, :error, [atom(l, :assertion_failed)])
        )

      {"std.decimal.==", xs} ->
        library(l, :ternlo_decimal, :equal, xs)

      {"std.decimal.!=", xs} ->
        {:op, l, :not, library(l, :ternlo_decimal, :equal, xs)}

      {"std.decimal." <> op, xs} ->
        {:op, l, Map.fetch!(@operators, op), library(l, :ternlo_decimal, :compare, xs),
         {:integer, l, 0}}

      {"std.map.get", [m, k]} ->
        x = var(l, "Found" <> id)

        {:case, l, library(l, :maps, :find, [k, m]),
         [
           clause(l, [{:tuple, l, [atom(l, :ok), x]}], {:tuple, l, [atom(l, :some), x]}),
           clause(l, [atom(l, :error)], atom(l, :none))
         ]}

      {"std.map.put", [m, k, v]} ->
        library(l, :maps, :put, [k, v, m])

      {op, [m, k]} when op in ["std.map.remove", "std.set.remove"] ->
        library(l, :maps, :remove, [k, m])

      {op, [m, k]} when op in ["std.map.contains", "std.set.contains"] ->
        remote(l, :is_map_key, [k, m])

      {op, [m]} when op in ["std.map.size", "std.set.size"] ->
        remote(l, :map_size, [m])

      {op, [m]} when op in ["std.map.keys", "std.set.to_list"] ->
        library(l, :maps, :keys, [m])

      {"std.map.values", [m]} ->
        library(l, :maps, :values, [m])

      {"std.set.from_list", [xs]} ->
        library(l, :maps, :from_keys, [xs, atom(l, true)])

      {"std.set.insert", [m, k]} ->
        library(l, :maps, :put, [k, atom(l, true), m])

      {"std.set.union", xs} ->
        library(l, :maps, :merge, xs)

      {"std.set.intersection", xs} ->
        library(l, :maps, :intersect, xs)

      {"std.set.difference", [a, b]} ->
        library(l, :maps, :without, [library(l, :maps, :keys, [b]), a])

      {"std.vector.from_list", xs} ->
        remote(l, :list_to_tuple, xs)

      {"std.vector.to_list", xs} ->
        remote(l, :tuple_to_list, xs)

      {"std.vector.length", xs} ->
        remote(l, :tuple_size, xs)

      {"std.vector.get", [v, i]} ->
        ok =
          {:op, l, :andalso, {:op, l, :>=, i, {:integer, l, 0}},
           {:op, l, :<, i, remote(l, :tuple_size, [v])}}

        x = remote(l, :element, [{:op, l, :+, i, {:integer, l, 1}}, v])
        branch(l, ok, {:tuple, l, [atom(l, :some), x]}, atom(l, :none))

      {"std.text.split_first_scalar", [input]} ->
        # Match only the prefix. Re-encoding one scalar preserves its exact UTF-8 bytes.
        code = var(l, "Scalar#{id}")
        rest = var(l, "Rest#{id}")
        head = {:bin_element, l, code, :default, [:utf8]}
        prefix = {:bin, l, [head, {:bin_element, l, rest, :default, [:binary]}]}
        step = {:tuple, l, [code, {:bin, l, [head]}, rest]}

        {:case, l, input,
         [
           clause(l, [{:bin, l, []}], atom(l, :none)),
           clause(l, [prefix], {:tuple, l, [atom(l, :some), step]}),
           clause(l, [any(l)], remote(l, :error, [atom(l, :invalid_utf8)]))
         ]}

      {"std.text.scalar_count", xs} ->
        remote(l, :length, [library(l, :unicode, :characters_to_list, xs)])

      {"std.text.grapheme_count", xs} ->
        library(l, :string, :length, xs)

      {"std.text.byte_length", xs} ->
        remote(l, :byte_size, xs)

      {"std.list.traverse", [xs, fun]} ->
        item = var(l, "Input#{id}")
        value = var(l, "Value#{id}")
        reason = var(l, "Reason#{id}")
        err = var(l, "Error#{id}")

        unwrap =
          {:case, l, {:call, l, fun, [item]},
           [
             clause(l, [{:tuple, l, [atom(l, :ok), value]}], value),
             clause(
               l,
               [{:tuple, l, [atom(l, :error), reason]}],
               remote(l, :throw, [{:tuple, l, [atom(l, :traverse_error), reason]}])
             )
           ]}

        callback = {:fun, l, {:clauses, [clause(l, [item], unwrap)]}}
        collected = library(l, :lists, :map, [callback, xs])

        catch_pattern =
          {:tuple, l, [atom(l, :throw), {:tuple, l, [atom(l, :traverse_error), err]}, any(l)]}

        {:try, l, [{:tuple, l, [atom(l, :ok), collected]}], [],
         [clause(l, [catch_pattern], {:tuple, l, [atom(l, :error), err]})], []}

      {"std.list.map", [xs, f]} ->
        library(l, :lists, :map, [f, xs])

      {"std.list.filter", [xs, f]} ->
        library(l, :lists, :filter, [f, xs])

      {"std.list.reverse", [xs]} ->
        library(l, :lists, :reverse, [xs])

      {"std.list.sum", [xs]} ->
        library(l, :lists, :sum, [xs])

      {"std.list.length", [xs]} ->
        remote(l, :length, [xs])

      {"std.list.first", [xs]} ->
        x = var(l, "Head#{id}")

        {:case, l, xs,
         [
           clause(l, [{:cons, l, x, any(l)}], {:tuple, l, [atom(l, :some), x]}),
           clause(l, [{nil, l}], atom(l, :none))
         ]}

      {"std.list.fold", [xs, initial, f]} ->
        x = var(l, "Item#{id}")
        acc = var(l, "Acc#{id}")
        flip = {:fun, l, {:clauses, [clause(l, [x, acc], {:call, l, f, [acc, x]})]}}
        library(l, :lists, :foldl, [flip, initial, xs])

      {"std.assert.equal", [x, y]} ->
        branch(
          l,
          {:op, l, :==, x, y},
          atom(l, :unit),
          remote(l, :error, [atom(l, :assertion_failed)])
        )

      {"std.assert.fail", [msg]} ->
        {:block, l, [msg, remote(l, :error, [atom(l, :assertion_failed)])]}
    end
  end

  defp branch(l, test, yes, no) do
    {:case, l, test, [clause(l, [atom(l, true)], yes), clause(l, [atom(l, false)], no)]}
  end

  # Erlang treats exceptions in guards as a mismatch. Only comparisons
  # that cannot fault, even on foreign terms, can join the native clauses.
  defp native_guard?(nil), do: true

  defp native_guard?(%{op: :operator, args: {op, left, right}})
       when op in ["==", "!=", "<", "<=", ">", ">="] do
    left.op in [:local, :literal] and right.op in [:local, :literal]
  end

  defp native_guard?(_), do: false

  defp cases({:var, l, _} = subject, arms) do
    {plain, guarded} = Enum.split_while(arms, fn {_, guard, _} -> native_guard?(guard) end)

    clauses =
      for {p, guard, body} <- plain do
        tests = if guard, do: [[emit(guard)]], else: []
        {:clause, p.line, [emit(p)], tests, [emit(body)]}
      end

    case guarded do
      [] ->
        {:case, l, subject, clauses}

      [{pat, guard, body} | rest] ->
        {setup, resume} = fallback(subject, pat, rest)
        test = branch(guard.line, emit(guard), emit(body), resume)
        fallback = [clause(pat.line, [emit(pat)], test), clause(l, [any(l)], resume)]
        {:block, l, setup ++ [{:case, l, subject, clauses ++ fallback}]}
    end
  end

  # Both paths may share a constant directly. Keep one lazy continuation
  # for everything else so suffix code and bindings are never duplicated.
  defp fallback(_, _, [{%{op: :wildcard}, nil, %{op: :variant, args: {_, []}} = tag}]),
    do: {[], emit(tag)}

  defp fallback({:var, l, _} = subject, pat, rest) do
    next = var(l, "Next#{elem(pat.span, 0)}")
    continuation = {:fun, l, {:clauses, [clause(l, [], cases(subject, rest))]}}
    {[{:match, l, next, continuation}], {:call, l, next, []}}
  end
end
