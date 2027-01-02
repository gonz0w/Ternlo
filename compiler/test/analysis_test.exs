defmodule Ternlo.AnalysisTest do
  use ExUnit.Case
  alias Ternlo.Analysis
  @examples Path.expand("../../examples", __DIR__)
  @rest Path.join(@examples, "rest")
  @saga Path.join(@examples, "durable/saga")
  @reading "web.validation.reading"

  test "trace direct callers and distinguish unknown edges" do
    assert {0, r} = Analysis.query(@saga, "warehouse.transfer.deliver")

    assert %{
             schema: 1,
             freshness: "current",
             coverage: %{dynamic: "unknown", external: "unknown"}
           } = r

    assert r.symbol.pure and r.symbol.result == "Decision"
    assert r.symbol.authority == []
    assert [%{caller: "warehouse.transfer.replay", path: "transfer.ternlo"}] = r.references
    assert r.symbol.definition.range.start.line == 157
    refute JSON.encode!(r) =~ @examples
    assert {1, %{error: "not_found"}} = Analysis.query(@saga, "warehouse.transfer.missing")
  end

  test "resolve aliases and bound pages to the same checked snapshot" do
    assert {0, first} = Analysis.query(@rest, @reading, limit: 1)
    assert first.symbol.result_obligation
    assert [%{caller: "web.app.put"}] = first.references
    assert first.next_offset == 1
    assert {0, last} = Analysis.query(@rest, @reading, snapshot: first.snapshot, offset: 1)
    assert [%{caller: "web.tests.strict_json"}] = last.references
    assert last.next_offset == nil
    assert {0, put} = Analysis.query(@rest, "web.app.put")
    assert [%{caller: nil}] = put.references
    assert [%{parameter: "repo", capabilities: ["database"]}] = put.symbol.authority
    assert {2, _} = Analysis.query(@rest, @reading, offset: 1)
    assert {2, _} = Analysis.query(@rest, @reading, limit: 101)
    assert {2, %{error: "unsupported_schema"}} = Analysis.query(@rest, @reading, schema: 2)
  end

  test "actor request and reply types have local source evidence" do
    assert {0, r} =
             Analysis.query(
               Path.join(@examples, "warehouse/src/stock.ternlo"),
               "warehouse.stock.Inventory"
             )

    refute r.symbol.signature =~ "reply("

    assert [
             %{name: "Reserve", args: ["Int"], reply: "Int", range: _},
             %{name: "Available", args: []}
           ] = r.symbol.messages
  end

  test "synthetic recovery adapters cannot borrow actor source spans" do
    audit = Path.join(@examples, "durable/audit")
    assert {0, %{symbol: %{kind: :persistent}}} = Analysis.query(audit, "warehouse.stock.Stock")

    for name <- ["stock_recover_trace", "stock_recover"] do
      assert {1, %{error: "not_found"}} = Analysis.query(audit, "warehouse.stock." <> name)
    end
  end

  @tag :tmp_dir
  test "shadowing, stale editor buffers and invalid disk edits", %{tmp_dir: dir} do
    path = Path.join(dir, "a.ternlo")

    src =
      "module demo\npure fn helper(x: Int) -> Int { x }\nfn shadow(helper: Int) -> Int { helper }"

    File.write!(path, src)

    assert {1, %{error: "rejected", diagnostics: [%{code: "E1002"}]}} =
             Analysis.query(dir, "demo.helper")

    src = String.replace(src, "helper: Int) -> Int { helper }", "x: Int) -> Int { x }")
    File.write!(path, src)
    assert {0, %{references: [], snapshot: id}} = Analysis.query(dir, "demo.helper")

    assert {2, %{freshness: "stale"}} =
             Analysis.query(dir, "demo.helper", buffers: %{"a.ternlo" => src <> "!"})

    File.write!(path, src <> "\n")
    assert {2, %{freshness: "stale"}} = Analysis.query(dir, "demo.helper", snapshot: id)
    File.write!(path, "module demo\nfn bad(")
    assert {1, %{error: "rejected", diagnostics: [_ | _]}} = Analysis.query(dir, "demo.helper")
  end
end
