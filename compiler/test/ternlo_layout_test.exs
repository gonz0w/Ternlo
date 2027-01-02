Code.require_file("../ops/self_hosting/layout_differential.exs", __DIR__)

defmodule Ternlo.TernloLayoutTest do
  use ExUnit.Case
  alias Ternlo.{BootstrapLexer, Layout, Lexer}
  alias Ternlo.LayoutDifferential, as: Diff

  @source Path.expand("../ops/self_hosting/frontend/layout.ternlo", __DIR__)

  test "a lost break and a shifted CRLF are detected" do
    {:ok, physical} = Lexer.scan("a\r\n// gap\nb")
    [a, nl, b, eof] = expected = Layout.logical(physical)
    assert nl.text == "\r\n"

    assert_raise RuntimeError, ~r/break token\[1\].kind/, fn ->
      Diff.compare!("break", expected, [a, b, eof])
    end

    assert_raise RuntimeError, ~r/span token\[1\].stop/, fn ->
      Diff.compare!("span", expected, [a, %{nl | stop: nl.stop + 1}, b, eof])
    end

    assert_raise RuntimeError, ~r/eof token\[3\].missing/, fn ->
      Diff.compare!("eof", expected, [a, nl, b])
    end
  end

  test "both layout passes receive identical physical tokens" do
    cases = Diff.verified_cases!()
    compare(Enum.map(cases, fn {id, _, _, physical, expected} -> {id, physical, expected} end))
  end

  test "the isolated Ternlo scanner and layout agree with the Elixir frontend" do
    cases = Diff.verified_cases!()

    streams =
      BootstrapLexer.with_lexer("ternlo", fn ->
        assert is_port(BootstrapLexer.active())

        for {id, source, origin, physical, expected} <- cases do
          assert {:ok, tokens} = BootstrapLexer.scan(source, origin)
          Diff.compare!(id, physical, tokens)
          {id, tokens, expected}
        end
      end)

    compare(streams)
  end

  defp compare(streams) do
    assert {:ok, artifact} = Ternlo.compile(File.read!(@source))

    inputs =
      for {_, tokens, _} <- streams do
        for t <- tokens, do: {Atom.to_string(t.kind), t.text, t.start, t.stop, t.line, t.column}
      end

    {out, status} =
      Ternlo.VM.execute([artifact], inputs, """
      Run = fun(Rows) ->
        Tokens = [{'Token',K,T,A,B,L,C} || {K,T,A,B,L,C} <- Rows],
        'frontend.layout':logical(Tokens)
      end,
      io:put_chars(base64:encode(term_to_binary(lists:map(Run, Input)))),
      halt().
      """)

    assert status == 0, String.slice(out, 0, 300)
    refute :code.is_loaded(:"frontend.layout")
    results = out |> Base.decode64!() |> :erlang.binary_to_term([:safe])
    assert length(results) == length(streams)

    Enum.zip_with(streams, results, fn {id, _, expected}, rows ->
      actual =
        Enum.map(rows, fn {:Token, k, t, i, j, l, c} ->
          %Ternlo.Token{
            kind: String.to_existing_atom(k),
            text: t,
            start: i,
            stop: j,
            line: l,
            column: c
          }
        end)

      Diff.compare!(id, expected, actual)
    end)
  end
end
