Code.require_file("../ops/self_hosting/declaration_differential.exs", __DIR__)

defmodule Ternlo.TernloDeclarationsTest do
  use ExUnit.Case
  alias Ternlo.DeclarationDifferential, as: Diff

  test "declaration nodes, field values, order and locations match Elixir" do
    Diff.verify!(:ok, [
      "module empty",
      "module a\npub async    fn load() -> List<Int> { [] }",
      "module a\npub fn square() { x => x * x }",
      "module a\nfn test(a, b: fn() -> Int, c: Int = 1, ) {}",
      "module a\n@check(.field, ..options)\nconst A: Int = f([1,2])",
      File.read!(Path.expand("../../verification/probe.ternlo", __DIR__)),
      File.read!(Path.expand("../ops/self_hosting/frontend/declarations.ternlo", __DIR__)),
      "module demo.core\r\n// é\r\nimport foo.bar as x\r\nimport more.{one, Two,}",
      "module data\npub type Pair<A,B> { left: A, right: B, }\nopaque type Id { value: Int }",
      "module data\ntype Choice<T> { Empty, Value(T), Pair((T, List<Map<Int, T>>), pkg.sub.Name) }",
      "module data\ntype Small = Int where value in -1_000..=12",
      "module api\ninterface Show<A> { pure fn show(x: A) -> String\nfn get() -> Int ! Missing }",
      "module api\nimpl<T> lib.Show<T> for Box<T> { fn show(x: T) { x } }",
      "module api\n@tag\n@doc(name: \"hi\", 1)\npub pure fn map<T: Sendable + lib.Show<Int>, U>(x: T, f: pure fn(T) -> U ! E, n: Int = g(1,2)) -> (U, Int) ! E { if true { x } else { x } }",
      "module api\nasync fn work() -> Int { 1 }\nconst Size: Int = 1 + 2",
      "module jobs\nactor Box { state n: Int = 0\non Put(x: Int) { x }\nask Read() -> Int { n } }",
      "module jobs\npersistent actor Log { state n: Int = 0\nsnapshot every 3\napply(e: Event) { n } }",
      "module jobs\nsupervisor Root { restart: Always\nwait: 2ms\nchild worker: Box = Box() }",
      "module deep\ntype Nest { x: " <>
        String.duplicate("List<", 64) <> "Int" <> String.duplicate(">", 64) <> " }",
      File.read!(Path.expand("../ops/self_hosting/frontend/layout.ternlo", __DIR__)),
      File.read!(Path.expand("../ops/self_hosting/scanner.ternlo", __DIR__))
    ])
  end

  test "malformed declarations agree on ordered diagnostics and recovery" do
    Diff.verify!(:error, [
      "module a\nconst X: Int =",
      "module a\nfn f(x: Int = ) {}",
      "module a\nsupervisor S { child x: Box = Box()\nlimit: 1 }",
      "module a\npersistent actor A { state x: Int = 1\nsnapshot every n }",
      "module a\ninterface A { async fn launch() -> Int }",
      "module a\n@tag()\npub fn f() {}",
      "",
      "module Bad",
      "module a\nimport X",
      "module a\nimport a.{}",
      "module a\nimport x.{1}",
      "module a\nimport x as",
      "module a\nimport x.{a b}",
      "module a\ntype X { A }\nimport late",
      "module a\npub fn f(x: List<Int",
      "module a\nfn f(x: (Int))",
      "module a\nfn f() ->",
      "module a\nfn f() -> Int !",
      "module a\nfn f() -> Int",
      "module a\nfn f<T: Sendable + Sendable>() {}",
      "module a\nasync fn f() {}",
      "module a\npub impl X for Y {}",
      "module a\nopaque type X = Int where n in 1..=2",
      "module a\ntype X = Int where n in " <> String.duplicate("1", 4097) <> "..=2",
      "module a\nactor Empty {}",
      "module a\nsupervisor S { delay: true }",
      "module a\n// é\r\nimport .bad\r\ntype O {}\r\nfn bad() ->",
      "module a" <> String.duplicate("\ntype broken", 24)
    ])
  end

  test "the adapter reconstructs nodes and rejects duplicate field names" do
    name = {:Leaf, {:Token, "name", "m", 7, 8, 1, 8}}
    fields = [{"items", {:Series, []}}, {"name", {:Series, [name]}}]
    assert Diff.decode({:Parsed, {:Branch, "module", 0, 8, fields}}) == Ternlo.parse("module m")

    assert_raise ArgumentError, ~r/duplicate/, fn ->
      Diff.decode({:Parsed, {:Branch, "module", 0, 8, fields ++ fields}})
    end
  end

  test "comparison detects order, span and diagnostic drift" do
    {:ok, tree} = Ternlo.parse("module m\nimport a\nimport b")
    {:error, [error]} = Ternlo.parse("module M")

    for {left, right} <- [
          {tree, %{tree | stop: tree.stop + 1}},
          {tree, put_in(tree.fields.items, Enum.reverse(tree.fields.items))},
          {error, %{error | message: "changed"}}
        ] do
      assert_raise RuntimeError, ~r/declaration mismatch/, fn ->
        Diff.compare!("control", Diff.project(left), Diff.project(right))
      end
    end
  end
end
