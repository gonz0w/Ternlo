defmodule Ternlo.CoreTest do
  use ExUnit.Case, async: true
  alias Ternlo.{Project, TestRunner}

  defp reject(body, code) do
    assert {:error, [%{code: ^code}]} = Ternlo.check("module demo\n" <> body)
  end

  defp execute(sources) do
    assert {:ok, entries} = Project.check(sources)
    assert {:ok, artifacts} = Project.compile(entries, :test)
    TestRunner.run(artifacts)
  end

  test "M4-01 imported APIs and first class references respect public visibility" do
    lib = "module demo.lib\npub pure fn identity<T>(x: T) -> T { x }"

    app = """
    module demo.app
    import demo.lib as lib
    import std.assert
    @test
    fn imported() {
        let f = lib.identity
        assert.equal(f(42), 42)
        assert.equal(lib.identity(true), true)
    }
    """

    assert {_, 0} = execute(%{"a" => app, "b" => lib})

    assert {:error, "a", [%{code: "E1004"}]} =
             Project.check(%{"a" => app, "b" => String.replace(lib, "pub ", "")})

    assert {:error, _, [%{code: "E4003"}]} =
             Project.check(%{"a" => "module a\nimport b", "b" => "module b\nimport a"})

    assert {:error, _, [%{code: "E4002"}]} =
             Project.check(%{"a" => "module a\nimport demo.lib.{hidden}", "b" => lib})

    reject("import missing", "E4001")
  end

  test "M4-02 rigid generics, records, variants, lists and inferred lambdas" do
    source = """
    module demo.generic
    import std.assert
    type Box<T> { item: T }
    type Choice<T> { Found(T), Empty }
    pure fn unwrap<T>(c: Choice<T>, fallback: T) -> T {
        match c { Found(x) => x, Empty => fallback }
    }
    pure fn identity<T>(x: T) -> T { x }
    @test
    fn values() {
        assert.equal(identity(true), true)
        assert.equal(identity(4), 4)
        assert.equal(Box(item: false).item, false)
        assert.equal(unwrap(Found(1), 2), 1)
        assert.equal(unwrap(Empty, true), true)
    }
    """

    assert {_, 0} = execute(%{"demo" => source})
    reject("fn bad<T>(x: T) -> T { 1 }", "E1001")
    reject("fn bad() { [1, true] }", "E1001")
    reject("fn bad() { [] }", "E1006")
    reject("fn bad() {\nlet f = x => x\nlet n = f(1)\nf(true)\n}", "E1001")
  end

  test "M4-03 constrained literals and dynamic checks count Unicode scalars" do
    source = """
    module demo.ranges
    import std.assert
    pub type Port = Int where value in 1..=65535
    type Pair = String where length in 2..=2
    @test
    fn ranges() {
        let p: Port = 443
        let flag: Pair = "🇨🇦"
        assert.equal(p.value(), 443)
        assert.equal(Port.parse(443), Some(p))
        assert.equal(Port.parse(0), None)
        assert.equal(Pair.parse("🇨🇦"), Some(flag))
        assert.equal(Pair.parse("🙂"), None)
    }
    """

    assert {_, 0} = execute(%{"demo" => source})
    reject("type Port = Int where value in 1..=65535\nfn f() -> Port { 65536 }", "E2201")
    reject("type Port = Int where value in 1..=65535\nfn f(n: Int) -> Port { n }", "E1001")

    reject(
      ~S|type One = String where length in 1..=1| <> "\n" <> ~S|fn f() -> One { "🇨🇦" }|,
      "E2201"
    )
  end

  test "M4-04 captured closures, higher order functions and collection operations" do
    source = """
    module demo.callbacks
    import std.assert
    import std.list
    pure fn above(n: Int) -> pure fn(Int) -> Bool { x => x > n }
    pure fn apply<T>(x: T, f: pure fn(T) -> T) -> T { f(x) }
    @test
    fn callbacks() {
        let xs = [1, 2, 3] |> list.filter(above(1))
        assert.equal(list.map(xs, x => x * 2), [4, 6])
        assert.equal(list.fold(xs, 0, (n, x) => n * 10 + x), 23)
        assert.equal(list.sum(xs), 5)
        assert.equal(list.length(xs), 2)
        assert.equal(list.first(list.reverse(xs)), Some(3))
        assert.equal(apply(5, n => n + 1), 6)
    }
    """

    assert {_, 0} = execute(%{"demo" => source})
    reject("import std.list\nfn f(log: fn(Int) -> Int) { list.map([1], x => log(x)) }", "E2001")
    reject("fn f(log: fn(Int) -> Int) -> pure fn(Int) -> Int { x => log(x) }", "E2001")
    reject("fn f(r: Result<Int, Bool>) { [r] }", "E3001")
  end

  test "M4-05 defaults apply only to direct calls and reorder by label" do
    sig = "pure fn digits(x: Int, y: Int = 2, z: Int = 3) -> Int { 100*x+10*y+z }\n"

    source = """
    module demo.defaults
    import std.assert
    #{sig}
    @test
    fn defaults() {
        let f = digits
        assert.equal(f(1, 2, 3), 123)
        assert.equal(digits(1, z: 5, y: 4), 145)
        assert.equal(1 |> digits(z: 7), 127)
    }
    """

    assert {_, 0} = execute(%{"demo" => source})

    for call <- ["digits(1,2)", "digits(1,y: 2,y: 3)", "digits(1,a: 4)", "let f = digits\nf(1)"] do
      reject(sig <> "fn bad() {\n" <> call <> "\n}", "E1003")
    end

    reject("fn bad(x: Int = true) { x }", "E1001")
  end

  test "M4-06 alert application, field projection and interpolation" do
    files = Path.wildcard(Path.expand("../../examples/alerts/src/*.ternlo", __DIR__))
    assert length(files) == 2
    assert {log, 0} = execute(Map.new(files, &{&1, File.read!(&1)}))
    assert log =~ "pass dashboard.main.measurements"
    reject(~S|fn f(secret: Secret<String>) { "{secret}" }|, "S1002")

    source = ~S'''
    module demo.text
    import std.assert
    @test
    fn text() {
        let n = 41
        let s = """
            {{value}} {n+1}
            valid {true}
            """
        assert.equal(s, "{{value}} 42\nvalid true")
    }
    '''

    assert {_, 0} = execute(%{"demo" => source})
  end

  test "M4-07 Option coverage" do
    sig = "fn f(x: Option<Int>) { match x { Some(n) => n"
    assert {:ok, _} = Ternlo.check("module example\n" <> sig <> ", None => 0 } }")
    reject(sig <> " } }", "E2041")
  end

  test "M4-08 build discovers tests and only explicit execution fails" do
    source = File.read!("../fixtures/v1/semantic/failing_test.ternlo")
    assert {:ok, artifact} = Ternlo.compile(source)
    assert artifact.manifest.tests == ["mismatch"]
    assert artifact.manifest.exports == []
    assert {log, 1} = execute(%{"demo" => source})
    assert log =~ "fail demo.failure.mismatch"
    reject("@test\nfn invalid() { 42 }", "E4101")
  end

  test "public variants retain their identity through imported generic types" do
    types = "module domain.types\npub type Choice<T> { Found(T), Empty }"

    app = """
    module domain.client
    import domain.types.{Choice}
    import std.assert
    pure fn read(c: Choice<Int>) -> Int {
        match c { Choice.Found(n) => n, Choice.Empty => 0 }
    }
    @test
    fn choices() {
        assert.equal(read(Choice.Found(7)), 7)
        assert.equal(read(Choice.Empty), 0)
    }
    """

    assert {_, 0} = execute(%{"types" => types, "app" => app})
  end

  test "no test invocation, import shadowing or implicit handling of pending Results" do
    reject("@test\nfn example() { () }\nfn run() { example() }", "E4101")
    reject("import std.list\nfn run(list: Int) { list }", "E1002")
    reject("fn run(r: Result<Int,Bool>) { r == r }", "E3001")

    reject(
      "import std.list\nfn run(xs: List<Int>) -> List<Result<Int,Bool>> { list.map(xs, x => Ok(x)) }",
      "E3001"
    )

    assert {:ok, _} =
             Ternlo.check(
               "module demo\ntype Signed = Int where value in -5..=5\nfn small() -> Signed { -3 }"
             )
  end
end
