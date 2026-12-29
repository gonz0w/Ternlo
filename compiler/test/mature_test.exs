defmodule Ternlo.MatureTest do
  use ExUnit.Case, async: true
  alias Ternlo.{Project, TestRunner, SQL}

  defp run_demo(source) do
    assert {:ok, entries} =
             Project.check(%{"demo" => "module demo\nimport std.assert\n" <> source})

    assert {:ok, artifacts} = Project.compile(entries, :test)
    assert {_, 0} = TestRunner.run(artifacts)
  end

  test "literal arms, field shorthand and callback inference before its generic owner" do
    run_demo("""
    import std.list
    type Pair { x: Int, y: Int }
    pure fn apply_to<T,U>(callback: pure fn(T) -> U, item: T) -> U { callback(item) }
    pure fn number(p: Pair) -> Int {
        let Pair(x:, y:) = p
        match x {
            1 | 3 | 5 => y,
            _ => 0,
        }
    }
    @test
    fn patterns() {
        let p = Pair(x: 3, y: 12)
        assert.equal(apply_to(q => q.y, p), number(p))
        assert.equal(list.zip([1, 2], [false]), [(1, false)])
        assert.equal(list.take(list.drop([1, 2], 1), 3), [2])
        assert.equal(list.any([1, 2], n => n > 1), true)
        assert.equal(list.all([1, 2], n => n < 3), true)
    }
    """)
  end

  test "one interface result determines the receiver of another" do
    run_demo("""
    interface Value<T> { pure fn get(self: Self) -> T }
    type Box<T> { contents: T }
    impl<T> Value<T> for Box<T> {
        pure fn get(self: Self) -> T { self.contents }
    }
    @test
    fn chained() {
        let boxed = Box(contents: Box(contents: 4))
        let result = Value.get(Value.get(boxed))
        assert.equal(result, 4)
    }
    """)
  end

  test "cold async functions join with input order and propagate results" do
    run_demo("""
    import std.task
    async fn double(x: Int) -> Int { x * 2 }
    @test
    fn joined() {
        let d = Deadline.after_ms(500)
        match task.all([double(2), double(1)], d) {
            Ok(xs) => assert.equal(xs, [4, 2]),
            Err(_) => assert.fail("join"),
        }
        match task.await(double(5), d) {
            Ok(x) => assert.equal(x, 10),
            Err(_) => assert.fail("await"),
        }
    }
    """)
  end

  test "no impure async body, crossing a task boundary with a grant, or unchecked remote protocol" do
    for body <- [
          "async fn bad() -> Deadline { Deadline.after_ms(5) }",
          "import std.task\nasync fn leak(x: Output) -> Output { x }\nfn go(x: Output, d: Deadline) { task.await(leak(x), d) }",
          "fn bad(x: RemoteClassifier, d: Deadline) { x.ask(Other(1,2,3),d) }",
          "fn bad(n: Int) { match n { 0 | x => x, _ => 1 } }"
        ] do
      assert {:error, _} = Ternlo.check("module demo\n" <> body)
    end
  end

  test "timeout tears down outstanding children and rejects excess concurrency" do
    parent = self()

    job = fn ->
      send(parent, {:child, self()})
      Process.sleep(1000)
    end

    assert {:error, :TimedOut} = :ternlo_mature.task_all([job], :ternlo_rt.deadline(50))
    assert_receive {:child, pid}
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}

    assert {:error, :Overloaded} =
             :ternlo_mature.task_all(List.duplicate(job, 17), :ternlo_rt.deadline(50))

    assert {:error, :Denied} =
             :ternlo_mature.ask({:classifier, 7, :ignored}, 8, 42, 300, :ignored)
  end

  test "retry shares an absolute deadline and never repeats ambiguous writes" do
    parent = self()

    for {reason, n} <- [Unavailable: 3, Overloaded: 3, OutcomeUnknown: 1, Denied: 1] do
      limit = :ternlo_rt.deadline(500)

      fun = fn d ->
        send(parent, {reason, d})
        {:error, reason}
      end

      assert {:error, ^reason} = :ternlo_mature.task_retry(3, limit, fun)
      for _ <- 1..n, do: assert_receive({^reason, ^limit})
      refute_received {^reason, _}
    end
  end

  test "generated selects bind scope first and validate columns and limits" do
    schema = SQL.load(Path.expand("../../examples/mature", __DIR__))

    plan = %{
      "from" => "events",
      "select" => ["sequence", "label"],
      "where" => ["alert"],
      "descending" => "sequence",
      "limit" => 16
    }

    q = SQL.select(schema, plan)
    assert q.params == ["bigint", "bigint", "boolean"]
    assert q.results == ["bigint", "text?"]
    assert q.sql =~ "tenant_id = $1 and sensor_id = $2 and alert = $3"

    for change <- [
          %{"limit" => 101},
          %{"where" => ["sensor_id"]},
          %{"select" => ["nope"]},
          %{"descending" => "bad order"}
        ] do
      assert_raise Mix.Error, fn -> SQL.select(schema, Map.merge(plan, change)) end
    end
  end

  test "properties replay and schedule exploration detects order dependence" do
    check = fn -> catch_error(:ternlo_mature.assert_property(16, 20, fn _ -> false end)) end
    assert {:property, 16, 1, _} = check.()
    assert check.() == check.()

    assert {:schedule, _} =
             catch_error(
               :ternlo_mature.assert_schedules([1, 2], 0, fn _, n -> n end, fn x -> x == 2 end)
             )
  end

  test "already expired deadlines never launch work" do
    parent = self()
    job = fn -> send(parent, :unexpected) end
    assert {:error, :TimedOut} = :ternlo_mature.task_await(job, :ternlo_rt.deadline(-1))
    refute_receive :unexpected, 10
  end

  @tag :tmp_dir
  test "compatibility protects existing signatures and actor protocols", %{tmp_dir: tmp} do
    old = Path.join(tmp, "old")
    new = Path.join(tmp, "new")
    File.mkdir!(old)
    File.mkdir!(new)

    baseline = %{
      format: 1,
      module: "demo",
      exports: [%{name: "fetch", pure: true}],
      types: [%{name: "Owner", messages: ["Read"]}]
    }

    write = fn dir, m -> File.write!(Path.join(dir, "demo.ternlo.json"), JSON.encode!(m)) end
    write.(old, baseline)
    write.(new, %{baseline | exports: baseline.exports ++ [%{name: "inspect"}]})
    assert Ternlo.Compatibility.check(old, new) == 1

    for delta <- [%{exports: [%{name: "fetch", pure: false}]}, %{types: []}] do
      write.(new, Map.merge(baseline, delta))
      assert_raise Mix.Error, fn -> Ternlo.Compatibility.check(old, new) end
    end
  end

  test "constant folding keeps source locations and cache invalidates on dependency edits" do
    modules = %{
      "x" => "module numbers\npub pure fn answer() -> Int { 6 * 7 }",
      "y" => "module client\nimport numbers\npure fn read() -> Int { numbers.answer() }"
    }

    assert {:ok, [entry | _] = entries} = Project.check(modules)
    assert {:ok, ^entries} = Project.check(modules)
    assert {:ok, ir} = Ternlo.IR.lower(entry.checked, entry.source)
    assert inspect(ir.functions) =~ "args: 42"

    assert {:error, "y", _} =
             Project.check(%{
               modules
               | "x" => "module numbers\npub pure fn answer() -> Bool { true }"
             })
  end
end
