Code.require_file("../ops/self_hosting/lexer_differential.exs", __DIR__)

defmodule Ternlo.LexerDifferentialTest do
  use ExUnit.Case
  alias Ternlo.LexerDifferential, as: Diff

  test "reference agrees on every pinned case" do
    assert :ok = Diff.verify!(&Ternlo.Lexer.scan/2)
  end

  test "each token field matters, including late tokens and EOF" do
    {:ok, [first, second, eof]} = Ternlo.Lexer.scan("a b")

    for {field, value} <- [kind: :type, text: "changed", start: 1, stop: 2, line: 2, column: 4] do
      changed = Map.replace!(second, field, value)
      mismatch!("a b", {:ok, [first, changed, eof]}, "token[1].#{field}")
    end

    mismatch!("a b", {:ok, [second, first, eof]}, "token[0].text")
    mismatch!("a b", {:ok, [first, second]}, "token[2].missing")
    mismatch!("a b", {:ok, [first, second, eof, eof]}, "token[3].extra")
  end

  test "each diagnostic field, result kind and error count matters" do
    {:error, [d]} = Ternlo.Lexer.scan("$")

    for {field, value} <- [
          code: "P0002",
          message: "changed",
          start: 1,
          stop: 1,
          line: 2,
          column: 2
        ] do
      mismatch!("$", {:error, [Map.replace!(d, field, value)]}, "diagnostic[0].#{field}")
    end

    mismatch!("$", {:error, []}, "diagnostic[0].missing")
    mismatch!("$", {:error, [d, d]}, "diagnostic[1].extra")
    mismatch!("$", {:ok, []}, "outcome")
    mismatch!("$", :unexpected, "outcome")
  end

  test "corpus runner actually calls its candidate and rejects shifted locations" do
    assert_raise RuntimeError, ~r/empty.*token\[0\].column/, fn ->
      Diff.verify!(fn "", loc ->
        {:ok, [eof]} = Ternlo.Lexer.scan("", loc)
        {:ok, [%{eof | column: eof.column + 1}]}
      end)
    end
  end

  test "fixture and reference drift stop before the candidate" do
    for {key, reason} <- [input: "fixture", output: "reference"] do
      pin = Map.replace!(Diff.pin("empty", "", Diff.origin()), key, "bad")

      assert_raise RuntimeError, ~r/#{reason}/, fn ->
        Diff.check!(pin, "", Diff.origin(), fn _, _ -> flunk("candidate ran") end)
      end
    end
  end

  defp mismatch!(source, result, field) do
    origin = Diff.origin()
    pin = Diff.pin("mutation", source, origin)

    error =
      assert_raise RuntimeError, fn ->
        Diff.check!(pin, source, origin, fn _, _ -> result end)
      end

    assert error.message =~ "mutation"
    assert error.message =~ field
    refute error.message =~ "changed"
  end
end
