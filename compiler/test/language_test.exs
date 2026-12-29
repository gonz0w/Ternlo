defmodule Ternlo.LanguageTest do
  use ExUnit.Case, async: true
  alias Ternlo.{Project, TestRunner}
  @root Path.expand("../../examples/core/src", __DIR__)
  @model File.read!(Path.join(@root, "model.ternlo"))
  @interface """
  interface Keyed {
      pure fn key(self: Self) -> Int
  }
  type Item { number: Int }
  """
  @impl_body "impl Keyed for Item { pure fn key(self: Self) -> Int { self.number } }"

  defp reject(body, code) do
    assert {:error, [%{code: ^code}]} = Ternlo.check("module demo\n" <> body)
  end

  test "M8 programs compile together and run on a clean Erlang VM" do
    sources = Map.new(Path.wildcard(Path.join(@root, "*.ternlo")), &{&1, File.read!(&1)})
    assert {:ok, entries} = Project.check(sources)
    assert {:ok, artifacts} = Project.compile(entries, :test)
    assert {log, 0} = TestRunner.run(artifacts)
    assert length(String.split(log, "\n", trim: true)) == 9
    assert log =~ "pass core.scalars.scalar_steps"
    model = Enum.find(artifacts, &(&1.name == "core.model"))
    assert %{opaque: true, name: "SensorId"} in model.manifest.types
    sample = Enum.find(model.manifest.exports, &(&1.name == "sample"))
    assert length(sample.parameters) == 1
    assert length(sample.interfaces) == 2
  end

  test "break and continue release the innermost lease before control resumes" do
    source = """
    module leases
    pub fn run(source:ReadFile) -> Unit ! CallError {
        for i in [1,2,3] {
            using input = source.open_read()? {
                let bytes_read = input.read_all(64)?
                if i == 1 { continue }
                break
            }
        }
    }
    """

    assert {:ok, entries} = Project.check(%{"leases" => source})
    assert {:ok, artifacts} = Project.compile(entries)

    {log, status} =
      Ternlo.VM.execute(artifacts, Path.expand("../../examples/resources/input.txt", __DIR__), """
      Grant=ternlo_resource:open(binary_to_list(Input)),
      {ok,unit}=leases:run(Grant),
      \#{opened:=2,closed:=2,active:=0}=ternlo_resource:stats(Grant),
      ternlo_resource:stop(Grant),
      halt(0).
      """)

    assert status == 0, log
  end

  test "numeric types never coerce and decimal division needs a rounding policy" do
    reject("fn f() { 1.00d / 3.0d }", "E8003")
    reject("fn f() { 1.0 + 1 }", "E1001")
    reject("fn f() { 1.0 + 1.00d }", "E1001")
    reject("fn f() { set { 1.0 } }", "E8001")
    reject("type Bad { secrets: Map<Output,Int> }", "E8001")
    reject("fn f() { " <> String.duplicate("9", 320) <> ".0 }", "E2201")
  end

  test "collection keys, values and pending obligations are checked" do
    reject(~S|fn f() { map { "x": 1, "x": 2 } }|, "E8001")
    reject("fn f() { map { 0: 1, -0: 2 } }", "E8001")
    reject("fn f(x: Int) { map { x: 1 } }", "E8001")
    reject("fn f(x: Secret<Int>) { set { x } }", "E8001")
    reject("fn f(x: Output) { set { (1,x) } }", "E8001")
    reject("fn f() { set {} }", "E1006")
    reject("fn f() { map { 1: 2, 3: false } }", "E1001")
    reject("fn f(x: Result<Int,Bool>) { map { 1: x } }", "E3001")
    reject("fn f() -> Byte { 256 }", "E2201")
    reject("import std.vector\nfn f() { vector.get(vector.from_list([1]),true) }", "E1001")
  end

  test "exhaustiveness, destructuring and loop control" do
    reject("fn f(xs: List<Int>) { match xs { [] => 1, [only] => only } }", "E2041")
    reject("fn f(xs: List<Int>) { match xs { [_, .._] => 1, [x] => x, [] => 0 } }", "E2042")
    reject("fn f(pair: (Bool,Int)) { match pair { (true,n) => n } }", "E2041")
    reject("fn f(x:Int) { match x { 1..=3 => 1, 4..=8 => 2, 2..=6 => 3, _ => 4 } }", "E2042")
    reject("fn f() { break }", "E8002")
    reject("fn f() { for n in [1] { let f = () => { continue } } }", "E8002")
    reject("fn f() { for n in [1] { n } }", "E1001")
    reject("fn f(xs:List<Int>) { let [x, ..tail] = xs }", "E2044")
    reject("type Box { x: Int, y: Int }\nfn f(box:Box) { let Box(x: n) = box }", "E1003")

    reject(
      "type Box { x: Result<Int,Bool>, y: Int }\nfn f(box:Box) { let Box(y: n, ..) = box }",
      "E3001"
    )
  end

  test "implementation ownership, bounds, signatures and purity" do
    reject(@interface <> "fn f<T>(x:T) { Keyed.key(x) }", "E8103")
    reject(@interface <> "fn f(x:Item) { Keyed.key(x) }", "E8103")
    reject(@interface <> "fn f<T: Missing>(x:T) { x }", "E8101")

    reject(
      @interface <> "impl Keyed for Int { pure fn key(self: Self) -> Int { self } }",
      "E8102"
    )

    reject(@interface <> String.replace(@impl_body, "pure ", ""), "E8102")
    reject(@interface <> String.replace(@impl_body, "-> Int", "-> Bool"), "E8102")
    reject(@interface <> String.replace(@impl_body, "key(", "bad("), "E8102")
    reject(@interface <> @impl_body <> "\n" <> @impl_body, "E1002")

    reject(
      @interface <> @impl_body <> "\nfn f<T: Keyed + Sendable>(x:T) -> T { x }\nfn g() { f(1) }",
      "E8103"
    )
  end

  test "imported opaque representations, sealed grants and generic contracts" do
    for {body, code} <- [
          {"fn f(x:m.SensorId) { x.number }", "E1004"},
          {"fn f() { m.SensorId(number: 0) }", "E1004"},
          {"fn f(x:m.SensorId) { let m.SensorId(number: n) = x }", "E1003"},
          {"fn f(x:m.Reading<Output>) { m.choose(x,x) }", "E5005"},
          {"fn f(x:m.Reading<Int>) -> Bool { m.Payload.read(x) }", "E1001"},
          {"fn f<T: m.Sequenced>(x:T) { m.choose(x,x) }", "E5005"},
          {"impl m.Sequenced for m.Reading<Int> { pure fn sequence_of(self: Self) -> Int { 1 } }",
           "E8102"}
        ] do
      assert {:error, "app", [%{code: ^code}]} =
               Project.check(%{
                 "model" => @model,
                 "app" => "module app\nimport core.model as m\n" <> body
               })
    end
  end
end
