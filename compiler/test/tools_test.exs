defmodule Ternlo.ToolsTest do
  use ExUnit.Case
  alias Ternlo.{Formatter, Workspace, Editor, REPL}
  @rest Path.expand("../../examples/rest", __DIR__)

  test "format preserves comments, expression tokens and literal whitespace" do
    input = "module demo\n\npure fn label( ) -> String {\n\"a  b\" // note\n}\n"
    assert {:ok, output} = Formatter.format(input)
    assert output == "module demo\n\npure fn label() -> String {\n    \"a  b\"  // note\n}\n"
    assert {:error, _} = Formatter.format("module demo\nfn broken(")
  end

  test "formatting all example projects is idempotent" do
    for file <- Path.wildcard(Path.join([@rest, "..", "*", "src", "**", "*.ternlo"])) do
      assert {:ok, formatted} = Formatter.format(File.read!(file)), file
      assert {:ok, ^formatted} = Formatter.format(formatted), file
    end
  end

  test "record completion is specific to the receiver" do
    assert {:ok, i} = Workspace.analyze(@rest)
    path = Path.join(@rest, "src/client.ternlo")
    src = i.sources[path]
    {start, _} = :binary.match(src, "r.sensor")
    state = %{root: @rest, buffers: %{path => src}, indexes: %{@rest => i}}

    p = %{
      "textDocument" => %{"uri" => Editor.uri(path)},
      "position" => Editor.pos(src, start + 2) |> JSON.encode!() |> JSON.decode!()
    }

    fields = Editor.feature("textDocument/completion", p, state)
    assert Enum.map(fields, & &1.label) == ~w(alert sensor sequence tenths)
  end

  @tag :tmp_dir
  test "docs escape comments and exclude private functions", %{tmp_dir: dir} do
    File.write!(
      Path.join(dir, "sample.ternlo"),
      "module sample\n/// <script>hi</script>\npub pure fn inc(n: Int) -> Int { n + 1 }\npure fn internal() -> Int { 0 }\n"
    )

    ExUnit.CaptureIO.capture_io(fn -> Ternlo.Docs.generate(dir, dir) end)
    html = File.read!(Path.join(dir, "index.html"))
    assert html =~ "&lt;script&gt;hi"
    assert html =~ "std.list.map"
    refute html =~ "internal"
  end

  test "REPL retains only successful bindings and imports project code" do
    initial = %{
      sources: Workspace.sources(@rest),
      queries: Workspace.queries(@rest),
      imports: [],
      bindings: []
    }

    assert {"Imported", s} = REPL.step("import web.validation as validate", initial)
    assert {"42 : Int", s} = REPL.step("let seq = 42", s)
    assert {"Int", ^s} = REPL.step(":type seq", s)
    assert {_, ^s} = REPL.step("let bad = unknown", s)

    assert {"{ok,42} : Result<Int, ServiceError>", ^s} =
             REPL.step(~s|validate.param(map { "seq": seq }, "seq")|, s)

    assert {_, ^initial} = REPL.step(":reset", s)
  end
end
