defmodule Ternlo.ContextTest do
  use ExUnit.Case
  alias Ternlo.Context
  @saga Path.expand("../../examples/durable/saga", __DIR__)
  @rest Path.expand("../../examples/rest", __DIR__)
  @retry "warehouse.transfer.retry"

  test "stable budget, coverage and expansion" do
    assert {0, full} = Context.fetch(@saga, @retry)
    assert full.units == "utf8_bytes" and full.omitted == 0 and full.next == nil
    assert [%{kind: "signature", id: @retry, origin: "checked"} | _] = full.items
    assert Enum.any?(full.items, &(&1.kind == "example" and &1.origin == "hint"))

    assert Enum.any?(
             full.items,
             &(&1.kind == "dependency" and &1.id == "warehouse.transfer.valid")
           )

    assert {0, page} = Context.fetch(@saga, @retry, budget: 470)
    assert byte_size(JSON.encode!(page)) <= 470 and page.omitted > 0
    assert {0, ^page} = Context.fetch(@saga, @retry, budget: 470)
    assert {0, more} = Context.fetch(@saga, @retry, cursor: page.next)
    assert full.items == page.items ++ more.items

    assert {2, %{error: "stale_cursor"}} =
             Context.fetch(@saga, @retry, task: "test", cursor: page.next)

    assert {2, %{error: "invalid_options"}} = Context.fetch(@saga, @retry, budget: 1)
    assert {2, %{error: "budget_too_small"}} = Context.fetch(@saga, @retry, budget: 256)
  end

  test "rank tests for a change and omit irrelevant sources" do
    assert {0, page} = Context.fetch(@rest, "web.validation.reading", task: "test")
    assert [%{kind: "signature"}, %{kind: "test", id: "web.tests.strict_json"} | _] = page.items
    refute JSON.encode!(page) =~ "reading_codec"
    assert {1, %{error: "not_found"}} = Context.fetch(@rest, "web.validation.unknown")
  end

  test "compiler hints are not checked facts" do
    assert {0, page} = Context.fetch(".", "E3001", task: "diagnose")
    assert [%{kind: "diagnostic", text: "E3001" <> _} | _] = page.items
    assert Enum.all?(page.items, &(&1.origin == "hint"))
    assert Enum.any?(page.items, &(&1.path == "lib/ternlo/checker/obligations.ex"))
    assert Enum.any?(page.items, &(&1.path == "test/checker_test.exs"))
    assert {0, mapped} = Context.fetch(".", "compiler:frontend")
    assert Enum.any?(mapped.items, &(&1.path == "test/bootstrap_frontend_test.exs"))
  end

  @tag :tmp_dir
  test "stale source, links and invalid changes", %{tmp_dir: root} do
    File.cp_r!(@saga, root)
    File.write!(Path.join(root, "unrelated.txt"), "DO NOT INCLUDE")
    assert {0, page} = Context.fetch(root, @retry, budget: 470)
    refute JSON.encode!(page) =~ "DO NOT INCLUDE"
    File.rename!(Path.join(root, "README.md"), Path.join(root, "old"))
    assert {2, %{error: "stale_cursor"}} = Context.fetch(root, @retry, cursor: page.next)
    assert {0, no_example} = Context.fetch(root, @retry)
    refute Enum.any?(no_example.items, &(&1.kind == "example"))
    File.write!(Path.join(root, "transfer.ternlo"), "module bad\nfn x(")
    assert {1, %{items: [%{kind: "diagnostic"} | _]}} = Context.fetch(root, @retry)
  end
end
