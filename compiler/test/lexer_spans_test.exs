Code.require_file("../ops/self_hosting/lexer_differential.exs", __DIR__)

defmodule Ternlo.LexerSpansTest do
  use ExUnit.Case
  alias Ternlo.{Diagnostic, Lexer, Token}
  alias Ternlo.LexerDifferential, as: Diff
  @source Path.join(__DIR__, "../ops/self_hosting/spans.ternlo")
  @offset %{start: 40, stop: 40, line: 7, column: 5}

  setup_all do
    assert {:ok, artifact} = Ternlo.compile(File.read!(@source))
    %{artifact: artifact}
  end

  # Supply hand-segmented text or a valid prefix and fixed error category.
  # The reference does not provide any cursor values to the candidate.
  defp probe(artifact, cases) do
    {output, status} =
      Ternlo.VM.execute([artifact], cases, """
      M = 'lexer.spans',
      Run = fun({{A,B,L,C},Chunks,Reason}) ->
        {Spans,Next} = lists:mapfoldl(fun(Text,Loc) ->
          {M:span(Loc,Text),M:advance(Loc,Text)}
        end, {'Location',A,B,L,C}, Chunks),
        case Reason of
          <<>> -> Spans ++ [M:span(Next,<<>>)];
          _ -> M:diagnostic(Next,binary_to_existing_atom(Reason,utf8))
        end
      end,
      io:put_chars(base64:encode(term_to_binary(lists:map(Run,Input)))),
      halt().
      """)

    assert status == 0, output
    refute :code.is_loaded(:"lexer.spans")
    output |> Base.decode64!() |> :erlang.binary_to_term([:safe])
  end

  defp origin(o), do: {o.start, o.stop, o.line, o.column}
  defp span(%Token{} = t), do: {:Location, t.start, t.stop, t.line, t.column}

  test "token and EOF spans use original bytes, scalar columns and physical lines", %{artifact: a} do
    cases =
      for o <- [Diff.origin(), @offset],
          chunks <- [
            [],
            ["\"e\u0301🐦\"", "+", "x"],
            ["// é", "\r\n", "name", "\n"],
            ["\"\"\"\n  中\n  \"\"\"", "+", "\"é\""],
            ["r\"🐦\"", ",", "\"hi {name}\""]
          ],
          do: {o, chunks}

    results = probe(a, for({o, chunks} <- cases, do: {origin(o), chunks, ""}))
    assert length(cases) == length(results)

    for {{o, chunks}, actual} <- Enum.zip(cases, results) do
      assert {:ok, tokens} = Lexer.scan(Enum.join(chunks), o)
      assert Enum.map(tokens, & &1.text) == chunks ++ [""]
      assert actual == Enum.map(tokens, &span/1)
    end
  end

  defp diagnostic({:Problem, code, message, i, j, line, column}) do
    %Diagnostic{code: code, message: message, start: i, stop: j, line: line, column: column}
  end

  test "diagnostics match the complete public shape and render without source text", %{
    artifact: a
  } do
    prefix = "// é\r\n\t\"e\u0301🐦\" "

    cases = [
      {"", :binary.copy(" ", 1_048_577), "SourceLimit"},
      {:binary.copy("+", 100_000), " ", "TokenLimit"},
      {:binary.copy("(", 128), "(", "DepthLimit"},
      {prefix, <<195>>, "BadBytes"},
      {prefix, <<"//", 255>>, "BadComment"},
      {prefix, <<34, 255, 34>>, "BadString"},
      {prefix, <<34, 123, 255, 125, 34>>, "BadInterpolation"},
      {prefix, <<36, 255>>, "Unexpected"},
      {prefix, "1__2", "BadDigits"},
      {prefix, "1.2_", "BadFraction"},
      {prefix, ~S|"\q"|, "BadEscape"},
      {prefix, ~S|r"unfinished|, "Unterminated"},
      {prefix, ~S|"}"|, "ClosingBrace"},
      {prefix, ~S|"{x|, "OpenInterpolation"},
      {prefix, ~S|"{ "x|, "InnerString"},
      {prefix, "\"{x" <> :binary.copy("{", 129), "InterpolationLimit"},
      {prefix, "\"\"\"x", "OpeningLine"},
      {prefix, "\"\"\"\nx\"\"\"", "ClosingLine"},
      {prefix, "\"\"\"\nx\n  \"\"\"", "Indentation"}
    ]

    inputs = for {before, _, reason} <- cases, do: {origin(@offset), [before], reason}
    results = probe(a, inputs)
    assert length(cases) == length(results)

    for {{before, bad, reason}, raw} <- Enum.zip(cases, results) do
      assert {:error, [expected]} = Lexer.scan(before <> bad, @offset)
      actual = diagnostic(raw)
      assert actual == expected, reason
      assert Diagnostic.render(actual, "input") == Diagnostic.render(expected, "input")
    end
  end

  test "an immediate diagnostic preserves a supplied range", %{artifact: a} do
    range = %{@offset | stop: 44}
    [raw] = probe(a, [{origin(range), [], "Unexpected"}])
    d = diagnostic(raw)
    assert {:error, [^d]} = Lexer.scan("$", range)
    assert Diagnostic.render(d, "input") == "input:7:5 P0003 unexpected character"
  end

  test "differential harness rejects a shifted candidate span", %{artifact: a} do
    src = "\"é\"$"
    [raw] = probe(a, [{origin(@offset), ["\"é\""], "Unexpected"}])
    d = diagnostic(raw)
    pin = Diff.pin("shift", src, @offset)
    assert :ok = Diff.check!(pin, src, @offset, fn _, _ -> {:error, [d]} end)

    assert_raise RuntimeError, ~r/diagnostic\[0\].stop mismatch/, fn ->
      Diff.check!(pin, src, @offset, fn _, _ -> {:error, [%{d | stop: d.stop + 1}]} end)
    end
  end
end
