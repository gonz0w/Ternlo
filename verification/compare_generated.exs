Code.require_file("conformance.exs", __DIR__)

defmodule CompareGenerated do
  alias Conformance, as: C
  @prefix "module gencheck\npub pure fn probe() -> Int { "
  @helper "pure fn delta(a: Int, b: Int) -> Int { a - b }\n"
  @seed 204

  def source(term), do: @prefix <> C.render(term) <> " }\n" <> @helper

  # Check the generated expression independently of either lexer.
  defp shape({a, b}, %{kind: :call, start: first, stop: last, fields: fields}, pos) do
    ^pos = first
    %{target: %{kind: :reference, fields: %{token: %{text: "delta"}}}, args: [x, y]} = fields
    mid = shape(a, x, pos + 6)
    finish = shape(b, y, mid + 2) + 1
    ^finish = last
  end

  defp shape(v, %{kind: :literal, start: first, stop: last, fields: fields}, pos) do
    ^pos = first
    text = C.render(v)
    ^text = fields.token.text
    finish = pos + byte_size(text)
    ^finish = last
  end

  defp inspect_term(term, valid) do
    text = source(term)
    {:ok, tokens} = Ternlo.BootstrapLexer.scan(text)

    for token <- tokens do
      true = token.text == binary_part(text, token.start, token.stop - token.start)
    end

    begin = byte_size(@prefix)
    finish = begin + byte_size(C.render(term))
    expected_tokens = C.tokens(term, begin)

    ^expected_tokens =
      for t <- tokens,
          t.start >= begin and t.stop <= finish,
          do: {t.kind, t.text, t.start, t.stop}

    {:ok, tree} = Ternlo.parse(text)
    [expr] = hd(tree.fields.items).fields.body.fields.items
    ^finish = shape(term, expr, begin)

    result =
      if valid do
        {:ok, ir} = Ternlo.lower(text)
        expected = C.eval(term)
        ^expected = observe(ir)
        :ok
      else
        # A mismatched function return is diagnosed on the enclosing block.
        {start, width} =
          if term == true,
            do: :binary.match(text, "{ true }"),
            else: :binary.match(text, "true")

        {:error, [%{code: "E1001", start: ^start, stop: stop} = d | _]} = Ternlo.check(text)
        true = stop == start + width
        d
      end

    {tokens, tree, result}
  end

  def observe(ir), do: eval(hd(ir.functions).body, %{})
  defp eval(%{op: :literal, args: n}, _), do: {n, []}
  defp eval(%{op: :local, args: %{id: id}}, env), do: {Map.fetch!(env, id), []}

  defp eval(%{op: :block, args: ops}, env) do
    {bindings, [last]} = Enum.split(ops, -1)

    {env, trace} =
      Enum.reduce(bindings, {env, []}, fn
        %{op: :bind, args: {%{args: %{id: id}}, rhs}}, {scope, t} ->
          {v, log} = eval(rhs, scope)
          {Map.put(scope, id, v), t ++ log}
      end)

    {v, log} = eval(last, env)
    {v, trace ++ log}
  end

  defp eval(%{op: :call, args: {"delta", [a, b], _}}, env) do
    {x, []} = eval(a, env)
    {y, []} = eval(b, env)
    {x - y, [{x, y}]}
  end

  defp compare(selector, mode, pairs) do
    run = fn ->
      observations =
        for {good, bad} <- pairs do
          {inspect_term(good, true), inspect_term(bad, false)}
        end

      # Only validated integer terms enter this compilation unit.
      functions =
        for {{term, _}, i} <- Enum.with_index(pairs) do
          "pub pure fn f#{i}() -> Int { #{C.render(term)} }\n"
        end

      {:ok, artifact} = Ternlo.compile("module gencheck\n" <> @helper <> Enum.join(functions))
      {observations, artifact}
    end

    apply(Ternlo.BootstrapLexer, selector, [mode, run])
  end

  def check(selector \\ :with_frontend) when selector in [:with_lexer, :with_frontend] do
    # Retain both mutation witnesses independently of future generator changes.
    pairs = [{{{0, 0}, {0, 1}}, true} | C.corpus(@seed)]
    {results, artifact} = compare(selector, "elixir", pairs)
    {^results, ^artifact} = compare(selector, "ternlo", pairs)
    expected = for {{term, _}, i} <- Enum.with_index(pairs), do: {"f#{i}", elem(C.eval(term), 0)}

    {log, status} =
      Ternlo.VM.execute([artifact], expected, """
      lists:foreach(fun({Name,Value}) ->
          Value = apply(gencheck,binary_to_existing_atom(Name,utf8),[])
      end,Input),
      halt(0).
      """)

    if status != 0, do: raise(log)

    IO.puts(
      "#{selector} seed #{@seed}: #{length(pairs)} valid IR traces and OTP values, #{length(pairs)} E1001 variants"
    )
  end
end
