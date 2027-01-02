defmodule Ternlo.Parser do
  @moduledoc "Recursive descent over a logical token stream, with precedence climbing for expressions."
  alias Ternlo.{Node, Diagnostic}

  @declarations [
    "async",
    "pub",
    "type",
    "pure",
    "fn",
    "const",
    "import",
    "@",
    "persistent",
    "actor",
    "supervisor"
  ]
  @compare ["==", "!=", "<", ">", "<=", ">="]
  @precedence %{
    "|>" => 1,
    "||" => 2,
    "&&" => 3,
    "==" => 4,
    "!=" => 4,
    "<" => 4,
    ">" => 4,
    "<=" => 4,
    ">=" => 4,
    "+" => 5,
    "-" => 5,
    "*" => 6,
    "/" => 6,
    "%" => 6
  }

  # The cursor is a shared token tuple and an index. A node spans its first
  # through last consumed token, excluding following comments and whitespace.
  defp tok({tokens, i}, n \\ 0), do: elem(tokens, min(i + n, tuple_size(tokens) - 1))
  defp text(s, n \\ 0), do: tok(s, n).text
  defp step({ts, i}), do: {ts, i + 1}

  defp node(kind, s, {tokens, i} = tail, fields) do
    {%Node{
       kind: kind,
       start: tok(s).start,
       stop: elem(tokens, i - 1).stop,
       fields: Map.new(fields)
     }, tail}
  end

  defp fail(s, message, code \\ "P1001"),
    do: throw({:parse, s, Diagnostic.new(tok(s), code, message)})

  defp expect(s, x) do
    if text(s) == x, do: step(s), else: fail(s, "expected '#{x}'")
  end

  defp accept(s, x), do: if(text(s) == x, do: {true, step(s)}, else: {false, s})

  defp take(s, kind) do
    if tok(s).kind != kind, do: fail(s, "expected #{kind}", "P1002")
    {tok(s), step(s)}
  end

  defp symbol(s) do
    if tok(s).kind not in [:type, :name], do: fail(s, "expected a name", "P1002")
    {tok(s), step(s)}
  end

  def parse(tokens) do
    start = {List.to_tuple(tokens), 0}
    {name, s} = path(expect(start, "module"))
    {items, tail, errors} = declarations(s, [], [], true)

    if errors == [] do
      {tree, _} = node(:module, start, tail, name: name, items: items)
      {:ok, tree}
    else
      {:error, errors}
    end
  catch
    {:parse, _, error} -> {:error, [error]}
  end

  defp declarations(s, items, errors, imports?) do
    if tok(s).kind == :eof or length(errors) >= 20 do
      {Enum.reverse(items), s, Enum.reverse(errors)}
    else
      case declaration_line(s, imports?) do
        {:ok, item, tail} -> declarations(tail, [item | items], errors, item.kind == :import)
        {:error, tail, error} -> declarations(sync(tail), items, [error | errors], imports?)
      end
    end
  end

  defp declaration_line(s, imports?) do
    {_, s} = take(s, :newline)
    if not imports? and text(s) == "import", do: fail(s, "imports must precede declarations")
    {item, tail} = declaration(s)
    {:ok, item, tail}
  catch
    {:parse, tail, error} -> {:error, tail, error}
  end

  defp sync(s) do
    cond do
      tok(s).kind == :eof -> s
      tok(s).kind == :newline and text(s, 1) in @declarations -> s
      true -> sync(step(s))
    end
  end

  defp path(s) do
    {name, s} = take(s, :name)

    if text(s) == "." and tok(s, 1).kind == :name do
      {more, s} = path(step(s))
      {[name | more], s}
    else
      {[name], s}
    end
  end

  defp declaration(start) do
    if text(start) == "import" do
      {name, s} = path(step(start))

      {members, s} =
        if text(s) == ".", do: enclosed(step(s), "{", "}", &symbol/1, true), else: {[], s}

      {as, s} = if members == [] and text(s) == "as", do: take(step(s), :name), else: {nil, s}
      node(:import, start, s, name: name, members: members, alias: as)
    else
      {attrs, s} = attributes(start, [])
      {pub, s} = accept(s, "pub")

      {item, tail} =
        case text(s) do
          "type" ->
            data(s)

          "const" ->
            {name, s} = take(step(s), :type)
            {type, s} = type_ref(expect(s, ":"))
            {value, s} = expr(expect(s, "="))
            node(:constant, start, s, name: name, type: type, value: value)

          x when x in ["fn", "pure", "async"] ->
            function(s)

          "persistent" ->
            persistent_actor(s)

          "actor" ->
            actor(s)

          "supervisor" ->
            supervisor(s)

          "interface" ->
            {name, t} = take(step(s), :type)
            {params, t} = optional_list(t, "<", ">", &take(&1, :type))
            {methods, t} = rows(expect(t, "{"), &function(&1, false))
            node(:interface, s, t, name: name, params: params, methods: methods)

          "impl" ->
            if pub, do: fail(s, "implementation visibility follows the type and interface")
            {vars, t} = optional_list(step(s), "<", ">", &take(&1, :type))
            {contract, t} = named_type(t)
            {owner, t} = named_type(expect(t, "for"))
            {methods, t} = rows(expect(t, "{"), &function/1)

            node(:impl, s, t,
              name: %{tok(s) | text: "$impl#{tok(s).start}"},
              contract: contract,
              owner: owner,
              generics: vars,
              methods: methods
            )

          "opaque" ->
            if text(s, 1) != "type", do: fail(s, "expected opaque type")
            {item, t} = data(step(s))
            if item.kind == :refinement, do: fail(s, "use an opaque record for a refined value")
            {%{item | fields: Map.put(item.fields, :opaque, true)}, t}

          _ ->
            fail(s, "expected a declaration")
        end

      node(item.kind, start, tail, Map.merge(item.fields, %{public: pub, attributes: attrs}))
    end
  end

  defp persistent_actor(start) do
    {name, t} = take(expect(step(start), "actor"), :type)
    {state, t} = take(expect(expect(t, "{"), "state"), :name)
    {type, t} = type_ref(expect(t, ":"))
    {initial, t} = expr(expect(t, "="))
    {_, t} = take(t, :newline)
    {interval, t} = take(expect(expect(t, "snapshot"), "every"), :int)
    {_, t} = take(t, :newline)
    {event, t} = take(expect(expect(t, "apply"), "("), :name)
    {payload, t} = type_ref(expect(t, ":"))
    {body, t} = block(expect(t, ")"))

    node(:persistent, start, expect(t, "}"),
      name: name,
      state: state,
      type: type,
      initial: initial,
      interval: interval,
      event: event,
      payload: payload,
      body: body
    )
  end

  defp actor(start) do
    {name, t} = take(step(start), :type)
    t = expect(t, "{")
    if text(t) == "}", do: fail(start, "actor requires state and handlers", "P1005")
    {state, t} = take(expect(t, "state"), :name)
    {type, t} = type_ref(expect(t, ":"))
    {initial, t} = expr(expect(t, "="))
    {_, t} = take(t, :newline)
    {handlers, t} = rows(t, &handler/1)

    node(:actor, start, t,
      name: name,
      state: state,
      type: type,
      initial: initial,
      handlers: handlers
    )
  end

  defp handler(s) do
    if text(s) not in ["on", "ask"], do: fail(s, "expected on or ask")
    {name, t} = take(step(s), :type)
    {params, t} = enclosed(t, "(", ")", &parameter/1)
    {output, t} = if text(s) == "ask", do: type_ref(expect(t, "->")), else: {nil, t}
    {body, t} = block(t)
    node(:handler, s, t, name: name, params: params, output: output, body: body)
  end

  defp rows(s, parse) do
    {item, t} = parse.(s)

    if text(t) == "}" do
      {[item], step(t)}
    else
      {_, t} = take(t, :newline)
      {more, t} = rows(t, parse)
      {[item | more], t}
    end
  end

  defp supervisor(start) do
    {name, t} = take(step(start), :type)
    {items, t} = rows(expect(t, "{"), &setting/1)
    {settings, children} = Enum.split_while(items, &(&1.kind == :setting))

    if children == [] or Enum.any?(children, &(&1.kind != :child)),
      do: fail(start, "expected settings followed by children")

    node(:supervisor, start, t, name: name, settings: settings, children: children)
  end

  defp setting(s) do
    if text(s) == "child" do
      {name, t} = take(step(s), :name)
      {type, t} = type_ref(expect(t, ":"))
      {init, t} = expr(expect(t, "="))
      node(:child, s, t, name: name, type: type, init: init)
    else
      {name, t} = take(s, :name)
      t = expect(t, ":")

      if tok(t).kind not in [:int, :type, :duration],
        do: fail(t, "expected literal supervisor policy")

      node(:setting, s, step(t), name: name, value: tok(t))
    end
  end

  defp attributes(s, acc) do
    if text(s) == "@" do
      {name, t} = take(step(s), :name)
      {args, t} = optional_list(t, "(", ")", &argument/1)
      {attr, t} = node(:attribute, s, t, name: name, args: args)
      {_, t} = take(t, :newline)
      attributes(t, [attr | acc])
    else
      {Enum.reverse(acc), s}
    end
  end

  defp optional_list(s, open, close, fun) do
    if text(s) == open, do: enclosed(s, open, close, fun, true), else: {[], s}
  end

  defp enclosed(s, open, close, fun, required \\ false) do
    s = expect(s, open)
    if required and text(s) == close, do: fail(s, "expected at least one element")
    sequence(s, close, fun, [])
  end

  defp sequence(s, close, fun, acc) do
    if text(s) == close do
      {Enum.reverse(acc), step(s)}
    else
      {item, t} = fun.(s)

      case text(t) do
        ^close -> {Enum.reverse([item | acc]), step(t)}
        "," -> sequence(step(t), close, fun, [item | acc])
        _ -> fail(t, "expected ',' or '#{close}'")
      end
    end
  end

  defp data(start) do
    {name, s} = take(step(start), :type)
    {params, s} = optional_list(s, "<", ">", &take(&1, :type))

    cond do
      text(s) == "=" ->
        {base, s} = take(step(s), :type)
        {measure, s} = take(expect(s, "where"), :name)
        {lo, s} = bound(expect(s, "in"))
        {hi, s} = bound(expect(s, "..="))

        node(:refinement, start, s,
          name: name,
          params: params,
          base: base,
          measure: measure,
          lo: lo,
          hi: hi
        )

      tok(s, 1).kind == :name ->
        {fields, s} = enclosed(s, "{", "}", &field/1, true)
        node(:record, start, s, name: name, params: params, fields: fields)

      true ->
        {variants, s} = enclosed(s, "{", "}", &variant/1, true)
        node(:variants, start, s, name: name, params: params, variants: variants)
    end
  end

  defp field(s) do
    {name, t} = take(s, :name)
    {type, t} = type_ref(expect(t, ":"))
    node(:field, s, t, name: name, type: type)
  end

  defp variant(s) do
    {name, t} = take(s, :type)
    {payload, t} = optional_list(t, "(", ")", &type_ref/1)
    node(:variant, s, t, name: name, payload: payload)
  end

  defp bound(s) do
    {negative, s} = accept(s, "-")
    {n, s} = take(s, :int)
    if byte_size(n.text) > 4096, do: fail(s, "range endpoint too large")
    {String.to_integer(String.replace(n.text, "_", "")) * if(negative, do: -1, else: 1), s}
  end

  defp type_ref(start) do
    if text(start) == "(" do
      {args, t} = enclosed(start, "(", ")", &type_ref/1, true)
      if length(args) < 2, do: fail(start, "tuple type requires at least two components")
      node(:type, start, t, path: [], name: %{tok(start) | text: "#tuple"}, args: args)
    else
      other_type(start)
    end
  end

  defp other_type(start) do
    if text(start) in ["pure", "fn"] do
      {pure, s} = accept(start, "pure")
      {args, s} = enclosed(expect(s, "fn"), "(", ")", &type_ref/1)
      {result, s} = type_ref(expect(s, "->"))
      {error, s} = if text(s) == "!", do: type_ref(step(s)), else: {nil, s}
      node(:function_type, start, s, pure: pure, args: args, result: result, error: error)
    else
      named_type(start)
    end
  end

  defp named_type(start) do
    {path, s} =
      if tok(start).kind == :name do
        {parts, t} = path(start)
        {parts, expect(t, ".")}
      else
        {[], start}
      end

    {name, s} = take(s, :type)
    {args, s} = optional_list(s, "<", ">", &type_ref/1)
    node(:type, start, s, path: path, name: name, args: args)
  end

  defp generic(s) do
    {tok, t} = take(s, :type)

    if text(t) == ":" do
      {bounds, u} = requirements(step(t))
      {{tok, bounds}, u}
    else
      {{tok, []}, t}
    end
  end

  defp requirements(s) do
    {bound, t} = named_type(s)

    if text(t) == "+" do
      {more, u} = requirements(step(t))
      {[bound | more], u}
    else
      {[bound], t}
    end
  end

  defp function(start), do: function(start, true)

  defp function(start, has_body) do
    {async, head} = accept(start, "async")
    {pure, s} = accept(head, "pure")
    {name, s} = take(expect(s, "fn"), :name)
    {vars, s} = optional_list(s, "<", ">", &generic/1)
    generics = Enum.map(vars, &elem(&1, 0))

    all =
      for {tok, bs} <- vars, b <- bs, do: %{b | fields: Map.put(b.fields, :var, "$" <> tok.text)}

    {sealed, contracts} =
      Enum.split_with(
        all,
        &(&1.fields.name.text == "Sendable" and &1.fields.path == [] and &1.fields.args == [])
      )

    bounds = Enum.map(sealed, & &1.fields.var)
    if Enum.uniq(bounds) != bounds, do: fail(start, "duplicate Sendable bound")
    {params, s} = enclosed(s, "(", ")", &parameter/1)
    {output, s} = if text(s) == "->", do: type_ref(step(s)), else: {nil, s}
    {error, s} = if output && text(s) == "!", do: type_ref(step(s)), else: {nil, s}
    {body, s} = if has_body, do: block(s), else: {nil, s}

    {output, body, pure} =
      if async do
        if !has_body or !output or not is_nil(error) or pure,
          do: fail(start, "async fn requires an explicit return type and a pure body")

        {out, _} =
          node(:function_type, start, s, pure: true, args: [], result: output, error: nil)

        {job, _} = node(:lambda, head, s, params: [], body: body)
        {wrapper, _} = node(:block, start, s, items: [job])
        {out, wrapper, true}
      else
        {output, body, pure}
      end

    node(:function, start, s,
      name: name,
      pure: pure,
      generics: generics,
      bounds: bounds,
      contracts: contracts,
      params: params,
      output: output,
      error: error,
      body: body
    )
  end

  defp parameter(s) do
    {name, t} = take(s, :name)
    {type, t} = if text(t) == ":", do: type_ref(step(t)), else: {nil, t}
    {default, t} = if text(t) == "=", do: expr(step(t)), else: {nil, t}
    node(:parameter, s, t, name: name, type: type, default: default)
  end

  defp block(s) do
    {items, t} = statements(expect(s, "{"), [])
    node(:block, s, t, items: items)
  end

  defp statements(s, acc) do
    if text(s) == "}" do
      {Enum.reverse(acc), step(s)}
    else
      {item, t} =
        case text(s) do
          "let" ->
            {pattern, t} = pattern(step(s))
            {type, t} = if text(t) == ":", do: type_ref(step(t)), else: {nil, t}
            {value, t} = expr(expect(t, "="))
            node(:let, s, t, pattern: pattern, type: type, value: value)

          "break" ->
            node(:break, s, step(s), [])

          "continue" ->
            node(:continue, s, step(s), [])

          _ ->
            expr(s)
        end

      cond do
        text(t) == "}" -> {Enum.reverse([item | acc]), step(t)}
        tok(t).kind == :newline -> statements(step(t), [item | acc])
        true -> fail(t, "expected a line break or '}'")
      end
    end
  end

  defp expr(s) do
    cond do
      text(s) == "(" and lambda_head?(step(s)) ->
        {params, t} = enclosed(s, "(", ")", &take(&1, :name))
        {body, t} = expr(expect(t, "=>"))
        node(:lambda, s, t, params: params, body: body)

      tok(s).kind in [:name, :wildcard] and text(s, 1) == "=>" ->
        {body, t} = expr(step(step(s)))
        node(:lambda, s, t, params: [tok(s)], body: body)

      true ->
        climb(s, 1)
    end
  end

  defp lambda_head?(s) do
    case {tok(s).kind, text(s), text(s, 1)} do
      {_, ")", "=>"} -> true
      {:name, _, ")"} -> text(s, 2) == "=>"
      {:name, _, ","} -> lambda_head?(step(step(s)))
      _ -> false
    end
  end

  defp climb(start, min) do
    {left, s} = unary(start)
    more(start, left, s, min)
  end

  defp more(start, left, s, min) do
    op = text(s)
    prec = Map.get(@precedence, op, 0)

    cond do
      prec < min ->
        {left, s}

      op == "|>" ->
        {callee, t} = symbol(step(s))
        {target, t} = node(:reference, step(s), t, token: callee)
        {target, t} = members(step(s), target, t)
        {args, t} = enclosed(t, "(", ")", &argument/1)
        if text(t) == "?", do: fail(t, "wrap the pipeline in parentheses before '?'", "P1102")
        {pipe, t} = node(:pipeline, start, t, input: left, target: target, args: args)
        more(start, pipe, t, min)

      true ->
        # A greater-than sign can also close a type argument list. Only
        # consume its continuation newline once we know it is an operator.
        rhs = if op == ">" and tok(s, 1).kind == :newline, do: step(step(s)), else: step(s)
        {right, t} = climb(rhs, prec + 1)

        if op in @compare and text(t) in @compare,
          do: fail(t, "comparisons cannot chain", "P1101")

        {tree, t} = node(:binary_op, start, t, left: left, op: tok(s), right: right)
        more(start, tree, t, min)
    end
  end

  defp unary(s) do
    if text(s) in ["!", "-"] do
      {value, t} = unary(step(s))
      node(:unary, s, t, op: tok(s), value: value)
    else
      {value, t} = primary(s)
      postfix(s, value, t)
    end
  end

  defp members(s, value, t) do
    if text(t) == "." do
      {name, u} = symbol(step(t))
      {tree, u} = node(:member, s, u, receiver: value, name: name)
      members(s, tree, u)
    else
      {value, t}
    end
  end

  defp postfix(s, value, t) do
    {value, t} = members(s, value, t)

    case text(t) do
      "(" ->
        {args, u} = enclosed(t, "(", ")", &argument/1)
        {call, u} = node(:call, s, u, target: value, args: args)
        postfix(s, call, u)

      "?" ->
        {wrap, u} = node(:propagate, s, step(t), value: value)
        postfix(s, wrap, u)

      _ ->
        {value, t}
    end
  end

  defp argument(s) do
    cond do
      text(s) == ".." ->
        {value, t} = expr(step(s))
        node(:named, s, t, name: tok(s), value: value)

      tok(s).kind == :name and text(s, 1) == ":" ->
        {value, t} = expr(step(step(s)))
        node(:named, s, t, name: tok(s), value: value)

      text(s) == "." ->
        {name, t} = take(step(s), :name)
        node(:projection, s, t, name: name)

      true ->
        expr(s)
    end
  end

  defp entry(s) do
    {k, t} = expr(s)
    {v, t} = expr(expect(t, ":"))
    {[k, v], t}
  end

  defp elements(s, parse) do
    {xs, t} =
      enclosed(s, "[", "]", fn u ->
        if text(u) == ".." do
          {v, w} = parse.(step(u))
          node(:spread, u, w, value: v)
        else
          parse.(u)
        end
      end)

    {head, tail} = Enum.split_while(xs, &(&1.kind != :spread))

    case tail do
      [] -> node(:list, s, t, items: head)
      [rest] -> node(:cons, s, t, items: head ++ [rest.fields.value])
      _ -> fail(s, "a single list tail must come last")
    end
  end

  defp before_block(s) do
    if text(s) in ["map", "set"] and text(s, 1) == "{" do
      node(:reference, s, step(s), token: tok(s))
    else
      expr(s)
    end
  end

  defp primary(s) do
    cond do
      text(s) == "using" ->
        {name, t} = take(step(s), :name)
        {acquire, t} = expr(expect(t, "="))
        {body, t} = block(t)
        node(:using, s, t, name: name, acquire: acquire, body: body)

      text(s) == "match" ->
        {value, t} = before_block(step(s))
        {arms, t} = enclosed(t, "{", "}", &arm/1, true)
        node(:match, s, t, value: value, arms: List.flatten(arms))

      text(s) == "if" ->
        conditional(s)

      text(s) == "{" ->
        block(s)

      text(s) == "(" ->
        {values, t} = enclosed(s, "(", ")", &expr/1)

        kind =
          case values do
            [] -> :unit
            [_] -> :group
            _ -> :tuple
          end

        node(kind, s, t, items: values)

      tok(s).kind in [:multi, :interpolated] ->
        string_expr(s)

      text(s) == "[" and text(s, 1) == "for" ->
        {pat, t} = pattern(step(step(s)))
        {source, t} = climb(expect(t, "in"), 1)
        {guard, t} = if text(t) == "if", do: climb(step(t), 1), else: {nil, t}
        {body, t} = expr(expect(t, "=>"))

        node(:comprehension, s, expect(t, "]"),
          pattern: pat,
          source: source,
          guard: guard,
          body: body
        )

      text(s) == "[" ->
        elements(s, &expr/1)

      text(s) in ["map", "set"] and text(s, 1) == "{" ->
        map = text(s) == "map"
        {xs, t} = enclosed(step(s), "{", "}", if(map, do: &entry/1, else: &expr/1))
        node(if(map, do: :map, else: :set), s, t, items: List.flatten(xs))

      text(s) == "bytes" and text(s, 1) == "[" ->
        bytes = text(s) == "bytes"
        {items, t} = enclosed(if(bytes, do: step(s), else: s), "[", "]", &expr/1)
        node(if(bytes, do: :bytes, else: :list), s, t, items: items)

      tok(s).kind in [:name, :type] ->
        node(:reference, s, step(s), token: tok(s))

      tok(s).kind in [:int, :float, :decimal, :string, :raw] or text(s) in ["true", "false"] ->
        node(:literal, s, step(s), token: tok(s))

      text(s) == "for" ->
        {pat, t} = pattern(step(s))
        {source, t} = before_block(expect(t, "in"))
        {body, t} = block(t)
        node(:loop, s, t, pattern: pat, source: source, body: body)

      true ->
        fail(s, "expected an expression", "P1003")
    end
  end

  defp string_expr(s) do
    token = tok(s)
    {_, parts} = Ternlo.TextLiteral.read(token.text, token)

    chunks =
      Enum.map(parts, fn
        {:text, txt} ->
          Ternlo.TextLiteral.decode(txt)

        {:expr, index, code} ->
          start = Ternlo.Lexer.position(token, binary_part(token.text, 0, index))

          case Ternlo.BootstrapLexer.scan(code, start) do
            {:ok, tokens} ->
              {item, t} = expr({List.to_tuple(Ternlo.Layout.logical(tokens)), 0})
              if tok(t).kind != :eof, do: fail(t, "expected end of interpolation")
              item

            {:error, [diag]} ->
              throw({:parse, s, diag})
          end
      end)

    node(:interpolate, s, step(s), parts: chunks)
  end

  defp conditional(s) do
    {condition, t} = before_block(step(s))
    {yes, t} = block(t)

    {no, t} =
      case {text(t), text(t, 1)} do
        {"else", "if"} -> conditional(step(t))
        {"else", _} -> block(step(t))
        _ -> {nil, t}
      end

    node(:if, s, t, condition: condition, then: yes, else: no)
  end

  defp arm(s) do
    {pat, t} = pattern(s)

    {pat, t} =
      if text(t) == "..=" and
           (pat.kind == :negative or (pat.kind == :literal and pat.fields.token.kind == :int)) do
        {lo, _} = bound(s)
        {hi, u} = bound(step(t))
        if lo > hi, do: fail(s, "empty interval")
        node(:interval, s, u, lo: lo, hi: hi)
      else
        {pat, t}
      end

    {patterns, t} = alternatives(t, [pat])
    {tokens, from} = t
    # A guard's closing arrow belongs to the arm, not a lambda.
    {guard, t} = if text(t) == "if", do: climb(step(t), 1), else: {nil, t}
    {body, t} = expr(expect(t, "=>"))

    if length(patterns) > 1 and
         Enum.any?(from..(elem(t, 1) - 1), fn i -> elem(tokens, i).text == "|" end),
       do: fail(s, "extract nested literal alternatives into a function")

    {Enum.map(patterns, fn p ->
       elem(node(:arm, s, t, pattern: p, guard: guard, body: body), 0)
     end), t}
  end

  defp alternatives(s, acc) do
    if text(s) == "|" do
      {p, t} = pattern(step(s))

      if length(acc) >= 16 or p.kind not in [:literal, :negative] or
           hd(acc).kind not in [:literal, :negative],
         do: fail(s, "use up to 16 literal alternatives")

      alternatives(t, [p | acc])
    else
      {Enum.reverse(acc), s}
    end
  end

  defp pattern_arg(s) do
    cond do
      text(s) == ".." ->
        node(:omit, s, step(s), [])

      tok(s).kind == :name and text(s, 1) == ":" ->
        {v, t} =
          if text(s, 2) in [",", ")"],
            do: node(:binding, s, step(step(s)), name: tok(s)),
            else: pattern(step(step(s)))

        node(:field_pattern, s, t, name: tok(s), value: v)

      true ->
        pattern(s)
    end
  end

  defp pattern(s) do
    cond do
      text(s) == "<" ->
        {parts, t} = segments(double(s, "<"), [])
        node(:binary_pattern, s, t, segments: parts)

      text(s) == "(" and text(s, 1) == ")" ->
        node(:unit, s, step(step(s)), [])

      text(s) == "[" ->
        elements(s, &pattern/1)

      text(s) == "(" ->
        {xs, t} = enclosed(s, "(", ")", &pattern/1, true)
        if length(xs) < 2, do: fail(s, "tuple pattern needs two or more components", "P1004")
        node(:tuple, s, t, items: xs)

      tok(s).kind == :type or (tok(s).kind == :name and text(s, 1) == ".") ->
        {alias_token, t} = if tok(s).kind == :name, do: {tok(s), step(step(s))}, else: {nil, s}
        {first, t} = take(t, :type)

        {owner, name, t} =
          if text(t) == "." do
            {last, u} = take(step(t), :type)
            {first, last, u}
          else
            {nil, first, t}
          end

        {payload, t} = optional_list(t, "(", ")", &pattern_arg/1)
        node(:constructor, s, t, name: name, args: payload, owner: owner, alias: alias_token)

      tok(s).kind == :name ->
        node(:binding, s, step(s), name: tok(s))

      tok(s).kind == :wildcard ->
        node(:wildcard, s, step(s), [])

      tok(s).kind in [:int, :string, :raw] or text(s) in ["true", "false"] ->
        node(:literal, s, step(s), token: tok(s))

      text(s) == "-" ->
        signed(s)

      true ->
        fail(s, "expected a pattern", "P1004")
    end
  end

  defp signed(s) do
    {int, t} = take(step(s), :int)
    node(:negative, s, t, token: int)
  end

  # Angle tokens remain separate for nested type arguments. A byte pattern
  # requires adjacent delimiters, including at its closing boundary.
  defp double(s, c) do
    if text(s) != c or text(s, 1) != c or tok(s).stop != tok(s, 1).start,
      do: fail(s, "expected '#{c}#{c}'", "P1201")

    step(step(s))
  end

  defp segments(s, acc) do
    cond do
      text(s) == ">" ->
        {Enum.reverse(acc), double(s, ">")}

      text(s) == ".." ->
        t = step(s)
        if tok(t).kind not in [:name, :wildcard], do: fail(t, "expected rest binding", "P1203")
        {rest, t} = node(:rest, s, step(t), name: tok(t))
        {_, t} = accept(t, ",")
        if text(t) != ">", do: fail(t, "rest must be the final binary segment", "P1203")
        {Enum.reverse([rest | acc]), double(t, ">")}

      true ->
        {part, t} = segment(s)

        case text(t) do
          "," -> segments(step(t), [part | acc])
          ">" -> {Enum.reverse([part | acc]), double(t, ">")}
          _ -> fail(t, "expected ',' or '>>'", "P1201")
        end
    end
  end

  defp segment(s) do
    if tok(s).kind not in [:name, :wildcard, :int] and text(s) != "-",
      do: fail(s, "expected a binary field", "P1201")

    {value, t} = pattern(s)
    format = expect(t, ":")

    case text(format) do
      "bytes" ->
        if value.kind not in [:binding, :wildcard],
          do: fail(s, "expected a bytes binding", "P1204")

        size = expect(step(format), "(")

        if tok(size).kind not in [:name, :int],
          do: fail(size, "expected a length or field name", "P1204")

        node(:segment, s, expect(step(size), ")"),
          value: value,
          format: tok(format),
          size: tok(size)
        )

      code ->
        if not Regex.match?(~r/^[ui](8|(16|32|64)(be|le))$/, code),
          do:
            fail(
              format,
              "invalid binary format, expected u8, i8 or a 16/32/64-bit integer with be/le",
              "P1202"
            )

        node(:segment, s, step(format), value: value, format: tok(format), size: nil)
    end
  end
end
