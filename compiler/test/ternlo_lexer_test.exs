Code.require_file("../ops/self_hosting/lexer_differential.exs", __DIR__)

defmodule Ternlo.TernloLexerTest do
  use ExUnit.Case
  alias Ternlo.LexerDifferential, as: Diff
  @dir Path.expand("../ops/self_hosting", __DIR__)
  @kinds ~w(eof newline doc comment raw string multi interpolated type wildcard keyword name decimal float int duration symbol)a

  setup_all do
    sources =
      for path <- Path.wildcard(Path.join(@dir, "*.ternlo")),
          into: %{},
          do: {Path.basename(path), File.read!(path)}

    assert Map.has_key?(sources, "scanner.ternlo")
    assert {:ok, entries} = Ternlo.Project.check(sources)
    assert {:ok, modules} = Ternlo.Project.compile(entries)
    %{modules: modules, sources: sources}
  end

  defp scan(modules, cases) do
    inputs = for {src, o} <- cases, do: {src, o.start, o.stop, o.line, o.column}

    {out, status} =
      Ternlo.VM.execute(modules, inputs, """
      Results = ['lexer.scanner':scan(S,{'Location',A,B,L,C}) || {S,A,B,L,C} <- Input],
      io:put_chars(base64:encode(term_to_binary(Results))),
      halt().
      """)

    assert status == 0, String.slice(out, 0, 500)
    refute :code.is_loaded(:"lexer.scanner")
    results = out |> Base.decode64!() |> :erlang.binary_to_term([:safe])
    assert length(results) == length(cases)

    Enum.zip_with(results, cases, fn
      {:error, {:Problem, code, msg, i, j, l, c}}, _ ->
        {:error,
         [%Ternlo.Diagnostic{code: code, message: msg, start: i, stop: j, line: l, column: c}]}

      {:ok, rows}, {src, o} ->
        tokens =
          Enum.map(rows, fn {k, i, j, l, c} ->
            assert i >= o.start and j >= i
            text = binary_part(src, i - o.start, j - i)
            assert String.valid?(text)
            kind = String.to_existing_atom(k)
            assert kind in @kinds
            %Ternlo.Token{kind: kind, text: text, start: i, stop: j, line: l, column: c}
          end)

        {:ok, tokens}
    end)
  end

  @tag timeout: 120_000
  test "stock OTP matches every frozen case", %{modules: ms} do
    assert :ok = Diff.verify!(fn src, o -> hd(scan(ms, [{src, o}])) end)
  end

  defp compare(ms, examples) do
    o = %{start: 42, stop: 42, line: 9, column: 7}
    cases = for s <- examples, do: {s, o}
    actual = scan(ms, cases)

    Enum.zip_with(cases, actual, fn {s, _}, result ->
      pin = Diff.pin("case " <> inspect(s, limit: 10, printable_limit: 40), s, o)
      Diff.check!(pin, s, o, fn _, _ -> result end)
    end)
  end

  test "scanner reads its own source", %{modules: ms, sources: sources} do
    compare(ms, Map.values(sources))
  end

  test "all lead bytes and number suffix boundaries", %{modules: ms} do
    compare(ms, for(byte <- 0..255, do: <<byte, 32, 43>>))

    compare(
      ms,
      for(
        base <- ["0", "0_0", "1_", "12345678", "123456789"],
        middle <- ["", ".0", ".0_1", ".0_", "..", ".x"],
        suffix <- ["", "_", "d", "s", "ms", "msx", "2"],
        do: base <> middle <> suffix
      )
    )
  end

  test "error precedence and multiline boundaries", %{modules: ms} do
    compare(ms, [
      <<"\"{x", 255, "}\"">>,
      <<"\"{x", 255>>,
      <<"\"{x\"", 255>>,
      <<"\"{x\"", 255, "\"}\"">>,
      <<"\"", 92, 255>>,
      <<"// ", 255, "\n$">>,
      <<"$", 255>>,
      "\"{a\nb}\"+",
      "\"\"\"\n\u2003x\n\u2003\"\"\"",
      "\"\"\"\n\ttext\n \"\"\"",
      "\"\"\"\n  a{b}c\n  d\n  \"\"\"",
      "\"\"\"\n  abc{f(\"}\")} \"\"\"",
      "\"\"\"\n  a\n\n  \"\"\"",
      "\"\"\"\n  a\n \t\n  \"\"\"",
      "\"\"\"\n\\n\n  \"\"\"",
      "\"\"\"\n  {{\n  \"\"\"",
      "\"\"\"bad",
      "\"\"\"\n",
      "\"\"\"\n\"\"\"",
      "\"\n",
      ~S|"a}"|,
      ~S|"{f("a\"}b")}"|,
      ~S|"a {{b}} c"|,
      ~S|r"{}"|
    ])
  end

  test "identifiers, maximal munch and errors", %{modules: ms} do
    compare(ms, [
      "module import as pub opaque type interface impl for fn pure actor let if else match in using break continue const where true false",
      "_ __ _1 Thing A2 a3 module_ module2 mod r r1",
      "1..=3 ... ==! || |> | / //\r\n///🐦\n////",
      "0.1 1_0.2_3d 12345678ms 3s 0. 1..2",
      "1_.4",
      "1e.2",
      "1.2dd",
      "1.2_",
      "7_0s",
      "123456789s",
      "1msx",
      "1d",
      "\r",
      "&",
      "🐦",
      <<255>>,
      <<47, 47, 195>>,
      <<114, 34, 255>>,
      <<34, 123, 255>>,
      <<34, 123, 255, 125, 34>>,
      ")(" <> :binary.copy("(", 128),
      :binary.copy("(", 128) <> :binary.copy(")", 128),
      :binary.copy(" ", 1_048_575) <> "+",
      :binary.copy(" ", 1_048_576) <> "$"
    ])
  end

  test "literal boundaries, escapes, indentation and interpolation", %{modules: ms} do
    nested = fn n -> "\"{x" <> :binary.copy("{", n) <> :binary.copy("}", n) <> "}\"" end

    compare(ms, [
      ~S|"{{}}\\\"\n\t"|,
      ~S|"x {f("}")} 🌱"|,
      ~S|"{x}"|,
      ~S|"}"|,
      ~S|"{|,
      ~S|"{"x|,
      "r\"x\n",
      "\"x\r",
      "\"\"\"x",
      "\"\"\"\nx\"\"\"",
      "\"\"\"\nx\n  \"\"\"",
      "\"\"\"\r\n\té\r\n\t\"\"\"",
      "\"\"\"\n  {x}\n  y\n  \"\"\"",
      "\"\"\"\n  x\n y\n  \"\"\"",
      "\"\"\"\n {x}\n  \"\"\"",
      nested.(128),
      nested.(129)
    ])
  end
end
