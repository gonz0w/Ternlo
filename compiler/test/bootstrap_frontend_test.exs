defmodule Ternlo.BootstrapFrontendTest do
  use ExUnit.Case
  alias Ternlo.{BootstrapLexer, Formatter, Project}

  @valid ~S|module sample
pub pure fn label(n: Int) -> String { "🌿 {n + 2}" }
|
  @invalid ~S|module sample
pub fn bad() { "🌿 {1 + }" }
|

  test "selected parsing, formatting and project diagnostics agree across worker lifetimes" do
    sources = [
      @valid,
      @invalid,
      "module a\nfn f() { let = 1 }\nfn g() { a + }",
      "module a\nfn f() { \"{~}\" }",
      "module x\nfn f() { 1 < 2 < 3 }",
      <<255>>,
      String.duplicate("(", 129),
      String.duplicate(" ", 1_048_577),
      File.read!(Path.expand("../../verification/probe.ternlo", __DIR__)),
      File.read!(Path.expand("../ops/self_hosting/frontend/declarations.ternlo", __DIR__))
    ]

    expected = Enum.map(sources, &Ternlo.parse/1)
    formats = Enum.map([@valid, @invalid], &Formatter.format/1)
    files = %{"sample" => @valid}
    assert {:ok, [reference]} = Project.check(files)
    invalid = Project.check(%{"sample" => @invalid})

    port =
      BootstrapLexer.with_frontend("ternlo", fn ->
        port = BootstrapLexer.active()
        assert is_port(port)
        assert BootstrapLexer.frontend?()
        assert Enum.map(sources, &Ternlo.parse/1) === expected
        assert Enum.map([@valid, @invalid], &Formatter.format/1) === formats
        assert {:ok, [actual]} = Project.check(files)
        assert actual.checked.tree === reference.checked.tree
        refute actual.checked.table == reference.checked.table
        assert Project.check(%{"sample" => @invalid}) === invalid

        for name <- [:"frontend.layout", :"frontend.declarations", :"lexer.scanner"],
            do: refute(:code.is_loaded(name))

        port
      end)

    assert Port.info(port) == nil
    refute BootstrapLexer.frontend?()

    assert BootstrapLexer.with_frontend("elixir", fn -> Enum.map(sources, &Ternlo.parse/1) end) ===
             expected
  end

  test "a lost frontend cannot satisfy a warm project check or become the default" do
    files = %{"sample" => @valid}

    assert_raise Ternlo.FrontendError, ~r/B1004.*--frontend elixir/, fn ->
      BootstrapLexer.with_frontend("ternlo", fn ->
        assert {:ok, _} = Project.check(files)
        Port.close(BootstrapLexer.active())
        Project.check(files)
      end)
    end

    assert is_nil(BootstrapLexer.active())
    refute BootstrapLexer.frontend?()
    assert {:ok, _} = Project.check(files)
  end
end
