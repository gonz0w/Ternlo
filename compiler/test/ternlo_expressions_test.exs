Code.require_file("../ops/self_hosting/declaration_differential.exs", __DIR__)

defmodule Ternlo.TernloExpressionsTest do
  use ExUnit.Case
  alias Ternlo.DeclarationDifferential, as: Diff

  defp wrap(body), do: "module demo\nfn f() { " <> body <> " }"

  test "full expressions retain precedence, spans and statement structure" do
    Diff.verify!(
      :ok,
      Enum.map(
        [
          "let x = 0",
          "match n { " <> Enum.join(1..16, " | ") <> " => 0 }",
          ~S|"nested {f("inner {n}")}"|,
          "match flag { true => 1, false => 0 }",
          "let <<_: bytes(3), x: u64le, .._>> = data",
          "let n: List<Int> = []",
          "a || b && !c == -d + e * f / g % h - i",
          "x >\n y |> lib.fn_name(1, x: y, .field, ..rest)",
          "(f(1).value? |> run())?.next()",
          "let (x, y) = (1, 2)\nif x { () } else if y { (y) } else { {} }",
          "using file = open()? { for (k, v) in map { break\ncontinue } }",
          "match set { -2..=1 => 1, 2 | 3 | -4 if ok => 2, _ => 0 }",
          "match x { lib.Choice.Some(a, b: [n, ..tail], c:, ..) => n, () => 1, [] => 2 }",
          "match x { <<-1: i8, n: u16be, b: bytes(n), ..rest,>> => rest, <<>> => bytes[0] }",
          "[for (k, v) in input if k > 0 => v + 1]",
          "[a, b, ..xs]",
          "map {a: set {1,2}, b: [3,4],}",
          "f(() => 0, (x, y,) => x + y, _ => 1, x => x)",
          ~S|"é {{x}} {a + 1} {if x { y } else { z }}\n"|,
          "\"\"\"\r\n  line\r\n  {x * 2}\r\n  \"\"\"",
          String.duplicate("(", 127) <> "x" <> String.duplicate(")", 127)
        ],
        &wrap/1
      )
    )
  end

  test "invalid input matches ordered diagnostics, including recovery" do
    bodies = [
      "x < y == z",
      "a |> f()?",
      "a |> +",
      "let = 1",
      "let (x) = y",
      "let [..xs, y] = z",
      "let <<a: u7>> = x",
      "let <<a: u8> > = x",
      "let <<..r, a: u8>> = x",
      "let <<1: bytes(n)>> = x",
      "let <<n: bytes(_)>> = x",
      "match a { x | 2 => 3 }",
      "match a { 4..=1 => 0 }",
      "match a { 1 | 2 => match b { 3 | 4 => 0 } }",
      "match a { " <> Enum.join(1..17, " | ") <> " => 1 }",
      ~S|"é {x y}"|,
      ~S|"{a + }"|,
      ~S|"{~}"|,
      "x y",
      "f(,)",
      "if x {} else 1"
    ]

    many = "module demo" <> String.duplicate("\nfn f() { let = 1 }", 24)
    assert {:error, errors} = Ternlo.parse(many)
    assert length(errors) == 20

    Diff.verify!(
      :error,
      Enum.map(bodies, &wrap/1) ++
        [
          many,
          "module demo\nfn f() {",
          "module demo\nfn f() { x",
          "module demo\nfn f() { \"{~}\" }\nfn bad() { let = 2 }",
          "module demo\nfn f(x: Int = 1 y) {}",
          "module demo\nfn f() { a + }\nfn g() { b c }\ntype broken"
        ]
    )
  end

  test "comparison points to the first changed field inside a function body" do
    {:ok, a} = Ternlo.parse(wrap("1 + 2"))
    {:ok, b} = Ternlo.parse(wrap("1 + 3"))

    assert_raise RuntimeError, ~r/body.fields.items\[0\].fields.right.fields.token.text/, fn ->
      Diff.compare!("literal", {:ok, a}, {:ok, b})
    end
  end

  test "real modules and the frontend parse themselves" do
    sources =
      for pattern <- [
            "../ops/self_hosting/*.ternlo",
            "../ops/self_hosting/frontend/*.ternlo",
            "../../examples/**/*.ternlo"
          ],
          path <- Path.wildcard(Path.expand(pattern, __DIR__)),
          do: File.read!(path)

    assert length(sources) >= 64
    Diff.verify!(:ok, sources)
  end
end
