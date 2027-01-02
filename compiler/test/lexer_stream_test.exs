defmodule Ternlo.LexerStreamTest do
  use ExUnit.Case
  alias Ternlo.Lexer

  @source Path.join(__DIR__, "self_hosting/stream.ternlo")
  @limit 100_000
  # Every four bytes emit four tokens and cross a line boundary.
  @full :binary.copy("+,\n+", div(@limit, 4))

  setup_all do
    assert {:ok, artifact} = Ternlo.compile(File.read!(@source))
    %{artifact: artifact}
  end

  defp compare(artifact, cases) do
    # Keep the large stream inside the VM and bound the failure output.
    {output, status} =
      Ternlo.VM.execute([artifact], cases, """
      lists:foreach(fun({Source,Expected}) ->
        Actual = 'audit.stream':scan(Source),
        true = (Expected =:= Actual)
      end, Input),
      halt().
      """)

    assert status == 0, output
    assert output == ""
    refute :code.is_loaded(:"audit.stream")
  end

  defp success(source, count) do
    assert {:ok, tokens} = Lexer.scan(source)
    assert length(tokens) == count + 1
    assert %{kind: :eof, start: n, stop: n} = List.last(tokens)
    assert n == byte_size(source)

    rows =
      for t <- tokens, do: {Atom.to_string(t.kind), t.text, t.start, t.stop, t.line, t.column}

    {source, {:ok, rows}}
  end

  defp failure(source, code, offset) do
    assert {:error, [%{code: ^code, start: ^offset} = d]} = Lexer.scan(source)
    {source, {:error, {d.code, d.message, d.start, d.stop, d.line, d.column}}}
  end

  test "empty, trivia and mixed streams preserve every token field", %{artifact: a} do
    compare(a, [success("", 0), success(" \t", 0), success(" +,\n\t+ ,\n", 6)])
  end

  test "exactly 100,000 tokens allow one final EOF", %{artifact: a} do
    compare(a, [success(@full, @limit)])
  end

  test "remaining input after the limit wins over trivia and other errors", %{artifact: a} do
    cases = for suffix <- ["+", " ", "$"], do: failure(@full <> suffix, "P0001", @limit)
    prefix = binary_part(@full, 0, @limit - 1)
    compare(a, [failure(prefix <> "$", "P0003", @limit - 1) | cases])
  end
end
