Code.require_file("../ops/self_hosting/lexer_differential.exs", __DIR__)

defmodule Ternlo.BootstrapLexerTest do
  use ExUnit.Case
  alias Ternlo.{BootstrapLexer, LexerDifferential, Project}

  test "the integrated scanner matches every pin, including interpolation offsets" do
    src = ~S|module probe
pub pure fn test() -> String { "é {1 + 2}" }
|
    files = %{"probe" => src}
    assert {:ok, [expected]} = Project.check(files)

    port =
      BootstrapLexer.with_lexer("ternlo", fn ->
        port = BootstrapLexer.active()
        assert is_port(port)
        assert :ok = LexerDifferential.verify!(&BootstrapLexer.scan/2)
        {:output, initial} = Port.info(port, :output)
        assert {:ok, _} = BootstrapLexer.scan(src)
        {:output, before} = Port.info(port, :output)
        assert {:ok, [actual]} = Project.check(files)
        assert actual.checked.tree == expected.checked.tree
        refute actual.checked.table == expected.checked.table
        {:output, after_parse} = Port.info(port, :output)
        assert after_parse - before > before - initial
        refute :code.is_loaded(:"lexer.scanner")
        port
      end)

    assert Port.info(port) == nil
    assert BootstrapLexer.active() == nil
  end

  test "worker loss cannot reuse an Elixir parse or silently fall back" do
    files = %{"p" => "module p\npub pure fn value() -> Int { 1 }"}
    assert {:ok, _} = Project.check(files)

    assert_raise Mix.Error, ~r/B1003/, fn ->
      BootstrapLexer.with_lexer("ternlo", fn ->
        Port.close(BootstrapLexer.active())
        Project.check(files)
      end)
    end

    assert BootstrapLexer.active() == nil
    assert {:ok, _} = Ternlo.parse(files["p"])
  end
end
