defmodule Ternlo.WebTest do
  use ExUnit.Case, async: true
  alias Ternlo.{Project, SQL}

  @root Path.expand("../../examples/rest", __DIR__)

  test "queries bind scope before explicit parameters and preserve nullability" do
    plan = SQL.load(@root)
    queries = plan["queries"]

    assert {["Database", "Int", "Bool", {"Option", ["String"]}, "Deadline"],
            {"Result", [{"List", ["Int"]}, "ServiceError"]}} =
             SQL.signature(queries, "record_event", nil)

    assert %{op: "update", params: ["bigint", "bigint", "bigint", "smallint"]} =
             SQL.parse(
               "UPDATE public.readings SET tenths=$4 WHERE tenant_id=$1 AND sensor_id=$2 AND sequence=$3 RETURNING sequence",
               plan
             )

    assert %{op: "delete"} =
             SQL.parse(
               "DELETE FROM public.events WHERE tenant_id=$1 AND sensor_id=$2 AND sequence=$3 RETURNING sequence",
               plan
             )

    for text <- [
          "SELECT sequence FROM public.readings WHERE sensor_id=$1 LIMIT 1",
          "SELECT sequence FROM public.readings WHERE tenant_id=$1 AND sensor_id=$2 LIMIT 101",
          "SELECT missing FROM public.readings WHERE tenant_id=$1 AND sensor_id=$2 LIMIT 1",
          "SELECT sequence FROM public.readings WHERE tenant_id=$2 AND sensor_id=$1 LIMIT 1",
          "UPDATE public.readings SET sensor_id=$3 WHERE tenant_id=$1 AND sensor_id=$2 RETURNING sequence",
          "DELETE FROM public.readings WHERE tenant_id=$1 AND sensor_id=$2 RETURNING sequence; SELECT 1"
        ] do
      assert_raise Mix.Error, ~r/S9001/, fn -> SQL.parse(text, plan) end
    end
  end

  test "a second schema checks without a live database or sensor names" do
    schema = %{
      "scope" => ["account", "book"],
      "tables" => %{
        "pages" => %{
          "columns" => %{
            "account" => "bigint",
            "book" => "bigint",
            "number" => "integer",
            "title" => "text?"
          },
          "key" => ["account", "book", "number"]
        }
      }
    }

    q =
      SQL.parse(
        "SELECT number,title FROM public.pages WHERE account=$1 AND book=$2 ORDER BY number ASC LIMIT 10",
        schema
      )

    src =
      "module books\nimport std.sql\npub fn list_pages(repo:Database,d:Deadline) -> List<(Int,Option<String>)> ! ServiceError { sql.pages(repo,d)? }"

    assert {:ok, _} = Project.check(%{"books" => src}, %{"pages" => q})

    assert {:error, _, [%{code: "E1001"}]} =
             Project.check(%{"books" => String.replace(src, "Option<String>", "String")}, %{
               "pages" => q
             })
  end

  test "query and client grants are effectful, local and fallible" do
    queries = SQL.load(@root)["queries"]

    for {f, code} <- [
          {"fn f(r:Database,d:Deadline) { sql.missing(r,d) }", "E9001"},
          {"fn f(r:Database,d:Deadline) { sql.store(r,42,true,d) }", "E1001"},
          {"fn f(r:Database,d:Deadline) { sql.store(r,42,3) }", "E1003"},
          {"pure fn f(r:Database,d:Deadline) { sql.history(r,d) }", "E2001"},
          {"fn f(r:Database,d:Deadline) { let ignored = sql.history(r,d)\n() }", "E3001"},
          {"pure fn f(c:HttpClient,d:Deadline) { http.request(c,\"GET\",\"/x\",JNull,d) }",
           "E2001"},
          {"fn sendable<T: Sendable>(x:T) -> T { x }\nfn f(r:Database) { sendable(Some(r)) }",
           "E5005"},
          {"fn sendable<T: Sendable>(x:T) -> T { x }\nfn f(c:HttpClient) { sendable([c]) }",
           "E5005"}
        ] do
      assert {:error, _, [%{code: ^code}]} =
               Project.check(
                 %{"m" => "module demo\nimport std.sql\nimport std.http\n" <> f},
                 queries
               )
    end
  end

  test "duplicate, ambiguous or unscoped routes fail before listen" do
    run = fn _, _, _, _ -> :ok end
    get = fn path -> {"GET", path, "read", run} end
    route = get.("/books/{book}/pages/{page}")

    for routes <- [
          [route, route],
          [route, get.("/books/{book}/pages/1")],
          [get.("/books/{x}")],
          [get.("/books/{book}/{book}")]
        ] do
      assert_raise MatchError, fn -> :ternlo_web.compile_routes(routes, "book") end
    end

    assert [_] = :ternlo_web.compile_routes([route], "book")
  end

  test "typed REST application and codecs run on stock OTP" do
    artifacts = Ternlo.CLI.compile(@root, :test)
    assert {log, 0} = Ternlo.TestRunner.run(artifacts)
    assert log =~ "pass web.tests.reading_codec"
    assert log =~ "pass web.tests.strict_json"
  end
end
