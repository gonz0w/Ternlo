defmodule LoweringCheck do
  @source File.read!(Path.join(__DIR__, "lowering.ternlo"))

  def check(rows) do
    false = :code.is_loaded(:lowering)
    baseline = build("elixir")
    ^baseline = build("ternlo")
    ^baseline = build("elixir")
    {artifact, _, _} = baseline
    false = :code.is_loaded(:lowering)
    check_ir(artifact.ir, rows)

    input =
      Enum.map(rows, fn row ->
        [x, expected, log] = String.split(row, ":")
        calls = String.split(log, ";") |> Enum.reject(&String.starts_with?(&1, "/("))
        {String.to_integer(x), expected, calls}
      end)

    runner = File.read!(Path.join(__DIR__, "forms.erl"))
    {log, status} = Ternlo.VM.execute([artifact], input, runner)
    if status != 0, do: raise(log)
    IO.puts("OTP matched helper calls, return values and caller recovery")
  end

  defp build(mode) do
    Ternlo.BootstrapLexer.with_lexer(mode, fn ->
      {:error, [%{code: "E1002"} = diagnostic | _]} =
        Ternlo.lower("module shadow\nfn f(x: Int) -> Int { let x = 2\nx }")

      {:ok, artifact} = Ternlo.compile(@source)
      false = :code.is_loaded(:lowering)
      {artifact, Ternlo.Forms.module(artifact.ir), diagnostic}
    end)
  end

  defp check_ir(ir, rows) do
    [probe] = Enum.filter(ir.functions, &(&1.name == "probe"))
    [%{args: %{id: key, name: "x"}, type: "Int"}] = probe.params
    %{op: :success, args: body} = probe.body
    %{op: :block, args: [binding, args]} = body
    %{op: :block, args: [left, right, call]} = args
    swapped = %{body | args: [binding, %{args | args: [right, left, call]}]}

    Enum.each(rows, fn row ->
      [input, _, _] = String.split(row, ":", parts: 3)
      x = String.to_integer(input)
      actual = observe(body, key, x)
      if row != actual, do: raise("Lean expected #{row}, IR produced #{actual}")
    end)

    "0:badarith:delta(0,1);/(100,0)" = observe(swapped, key, 0)
    # Recompile the mutated tree to check the real private catch boundary.
    mutated = %{probe | body: %{probe.body | args: swapped}}

    functions =
      Enum.map(ir.functions, fn
        ^probe -> mutated
        other -> other
      end)

    {:ok, bad} = Ternlo.emit(%{ir | functions: functions}, @source)
    false = :code.is_loaded(:lowering)

    fault = """
    try lowering:probe(0) of _ -> halt(1) catch error:badarith -> halt(0) end.
    """

    {_, 0} = Ternlo.VM.execute([bad], [], fault)
    IO.puts("IR matched five source observations and detected reordered arguments")
  end

  defp observe(body, key, x) do
    {result, trace} = eval(body, %{key => x}, [])
    "#{x}:#{result}:" <> Enum.join(trace, ";")
  catch
    {:exit, result, trace} -> "#{x}:#{result}:" <> Enum.join(trace, ";")
  end

  defp eval(%{op: :literal, type: "Int", args: n}, _, t), do: {n, t}
  defp eval(%{op: :local, type: "Int", args: %{id: k}}, env, t), do: {Map.fetch!(env, k), t}
  defp eval(%{op: :block, args: ops}, env, t), do: block(ops, env, t)

  defp eval(%{op: :propagate, args: %{op: :call, args: {"guard_value", args, _}}}, env, t),
    do: invoke("guard_value", args, env, t)

  defp eval(%{op: :call, args: {"delta", args, _}}, env, t), do: invoke("delta", args, env, t)
  defp eval(%{op: :operator, args: {"/", a, b}}, env, t), do: invoke("/", [a, b], env, t)

  defp block([last], env, t), do: eval(last, env, t)

  defp block([%{op: :bind, args: {%{args: %{id: k}}, rhs}} | rest], env, t) do
    {v, t} = eval(rhs, env, t)
    false = Map.has_key?(env, k)
    block(rest, Map.put(env, k, v), t)
  end

  defp invoke(name, [a, b], env, t) do
    {x, t} = eval(a, env, t)
    {y, t} = eval(b, env, t)
    t = t ++ ["#{name}(#{x},#{y})"]

    case name do
      "guard_value" when x < 0 -> throw({:exit, "Rejected", t})
      "/" when y == 0 -> throw({:exit, "badarith", t})
      "/" -> {div(x, y), t}
      _ -> {x - y, t}
    end
  end
end

LoweringCheck.check(System.argv())
