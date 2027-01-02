Code.require_file("../ops/self_hosting/resolution_differential.exs", __DIR__)

defmodule Ternlo.ResolutionTest do
  use ExUnit.Case
  alias Ternlo.{Project, ResolutionDifferential}

  @lib """
  module lib.api
  pub type Box<T> { item: T }
  pub type State { Ready, Busy(Int) }
  pub pure fn id<T>(x: T) -> T { x }
  pure fn hidden() -> Int { 1 }
  """
  @app """
  module client
  import lib.api as api
  import lib.api.{Box, id, State}
  pub pure fn read(x: Box<Int>) -> Int { api.id(id(x.item)) }
  pub pure fn pass(x: api.Box<Int>) -> Box<Int> { x }
  pub pure fn busy() -> State { State.Ready }
  """
  @valid [
    %{
      "a" => "module a\npub const N: Int = 2",
      "b" => "module b\nimport a as lib\npub fn f(x: Int = lib.N) -> Int { x }"
    },
    %{
      "a" => "module a\npub const N: Int = 2",
      "b" => "module b\nimport a.{N}\npub fn f(x: Int = N) -> Int { x }"
    },
    %{
      "a" =>
        "module a\npub type Signed = Int where value in -5..=5\ntype Pair = String where length in 2..=2"
    },
    %{
      "lib" => @lib,
      "app" =>
        "module app\nimport lib.api.{State}\npure fn read(c: State) -> Int { match c { State.Busy(n) => n, State.Ready => 0 } }"
    },
    %{"x" => "module x\nimport std.sequence.{count}\nfn n() { count([1], x => true) }"},
    %{"a" => @lib, "b" => @app, "c" => "module top\nimport client\nfn f() { client.busy() }"},
    %{"a" => "module a\npub type Tree<T> { Leaf(T), Branch(Tree<T>, Tree<T>) }"},
    %{"a" => "module a\nfn f(x: pure fn(Int) -> Int ! String) -> Unit { () }"},
    %{"a" => @app, "b" => @lib},
    %{
      "a" => @lib,
      "b" => @app,
      "c" =>
        "module top\nimport client\nimport lib.api as lib\nfn f(x: lib.Box<Int>) -> Int { client.read(x) }"
    },
    %{"x" => "module x\npure fn f(n: Int) -> Int { g(n) }\npure fn g(n: Int) -> Int { f(n) }"},
    %{
      "x" =>
        "module x\nimport std.list.{reverse}\npure fn a() -> List<Int> { reverse(b()) }\npure fn b() -> List<Int> { [1] }"
    }
  ]
  @bad [
    {"E2002",
     %{
       "a" => "module a\nconst N: Int = 2",
       "b" => "module b\nimport a as lib\npub fn f(x: Int = lib.N) -> Int { x }"
     }},
    {"E1004", "type A { n: Missing, n: Int }"},
    {"E1004", "type A { B(Missing), B }"},
    {"E2201", "type Bad = Int where value in 2..=1"},
    {"E2201", "type Bad = String where length in -1..=1"},
    {"E4101", "@test\nfn run(x: Int) { () }"},
    {"E1005", "@bogus\nfn run() { () }"},
    {"E1002", "import lib.api as a\nfn f() { a.hidden() }\nfn f() { 2 }"},
    {"E9001", "import std.sql\nfn f() { sql.nope() }"},
    {"E1002", "import std.list\nfn f(list: Int) { list }"},
    {"E1002", "fn f(x: Int, x: Int) { x }"},
    {"E1003", "fn f(x: Int = 1, y: Int) { y }"},
    {"E2002", "fn f(x: Int = UNKNOWN) { x }"},
    {"E2002", "fn f(x: Int = 1 + 2) { x }"},
    {"E1003", "const A: Int = B\nconst B: Int = A"},
    {"E9001", "import std.sql.{missing}"},
    {"E4001", "fn f() { let x: missing.Type = 1\nx }"},
    {"E4003", %{"a" => "module a\nimport b", "b" => "module b\nimport a"}},
    {"E4003", %{"a" => "module a", "b" => "module a"}},
    {"E4003", %{"a" => "module ternlo_rt"}},
    {"E4001", "import absent"},
    {"E1004", "import lib.api as a\nfn get() { a.hidden() }"},
    {"E1004", "import std.list\nfn get() { list.nope() }"},
    {"E4001", "fn f(x: lib.api.Box<Int>) { x }"},
    {"E1002", "type A<T, T> { n: T }"},
    {"E1002", "type A<Int> { n: Int }"},
    {"E1004", "import lib.api.{State}\nfn f() { State.Nope }"},
    {"E1002", "import lib.api as api\nimport lib.api as api"},
    {"E4001", "fn f(x: absent.X) { x }\nfn f() { 0 }"},
    {"E1004", "import lib.api as a\nfn f(x: a.SecretType) { x }"},
    {"E4002", "// é\nimport lib.api.{hidden}"},
    {"E1002", "import lib.api as x\nimport lib.api as x"},
    {"E1002", "import lib.api.{id}\nfn id() { 1 }"},
    {"E1002", "import lib.api as id\nimport lib.api.{id}"},
    {"E1004", "import std.list.{nope}"},
    {"E4001", "fn f(x: bad.Box) { x }"},
    {"E1004", "fn f(x: Missing) { x }"},
    {"E1003", "import lib.api.{Box}\nfn f(x: Box) { x }"},
    {"E1007", "type Hidden { n: Int }\npub fn f(x: Hidden) -> Int { x.n }"},
    {"E1002", "type A { n: Int, n: String }"},
    {"E1002", "type A { Z }\ntype B { Z }"},
    {"E1002", "fn f() { 1 }\nfn f() { 2 }"},
    {"E1003", "pub fn f(x) { x }"},
    {"E1003", "fn f() { g() }\nfn g() { f() }"},
    {"E4001", "import absent\nfn f() { 1 }\nfn f() { 1 }"}
  ]

  @tag timeout: 120_000
  test "compare dependency order, resolved names, signatures and exact diagnostics" do
    real =
      for dir <- ~w(sensors core alerts),
          file <- Path.wildcard("../examples/#{dir}/src/*.ternlo"),
          into: %{},
          do: {file, File.read!(file)}

    assert map_size(real) >= 9

    self_hosting =
      for file <- Path.wildcard("ops/self_hosting/**/*.ternlo"),
          into: %{},
          do: {file, File.read!(file)}

    assert map_size(self_hosting) >= 8
    valid = [real, self_hosting | @valid]

    bad =
      for {code, input} <- @bad do
        files =
          if is_map(input), do: input, else: %{"x" => "module client\n" <> input, "lib" => @lib}

        assert {:error, _, [%{code: ^code}]} = Project.check(files)
        files
      end

    for files <- valid, do: assert({:ok, _} = Project.check(files))
    assert :ok = ResolutionDifferential.verify!(valid ++ bad)
  end
end
