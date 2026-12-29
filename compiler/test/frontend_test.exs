defmodule Ternlo.FrontendTest do
  use ExUnit.Case, async: true
  alias Ternlo.{Diagnostic, Lexer}
  @decoder File.read!("../fixtures/v1/valid/decoder.ternlo")

  test "the decoder fixture stays aligned with the service chapter without optional derives" do
    [_, source | _] =
      File.read!("../design/services.md") |> String.split(["\x60\x60\x60rust\n", "\x60\x60\x60"])

    assert String.replace(source, "@derive(Equal)\n", "") == @decoder
  end

  test "decoder preserves declaration, pattern, guard and propagation structure" do
    assert {:ok, tree} = Ternlo.parse(@decoder)
    assert Enum.map(tree.fields.name, & &1.text) == ["sensors", "wire"]

    assert [%{kind: :record}, %{kind: :variants}, %{kind: :function, fields: f}] =
             tree.fields.items

    assert f.pure and f.public
    assert f.name.text == "decode"
    assert f.output.fields.name.text == "Reading"
    assert f.error.fields.name.text == "FrameError"
    assert [%{kind: :let, fields: %{value: choice}}, %{kind: :propagate}] = f.body.fields.items
    assert choice.kind == :match
    [first, second, last] = choice.fields.arms
    binary = first.fields.pattern
    assert binary.kind == :binary_pattern
    assert Enum.map(binary.fields.segments, & &1.fields.format.text) == ["u8", "u32be", "i16be"]

    assert binary_part(@decoder, binary.start, binary.stop - binary.start) ==
             "<<1:u8, seq:u32be, temp:i16be>>"

    assert second.fields.guard.fields.op.text == "!="
    assert last.fields.pattern.kind == :wildcard
  end

  test "physical trivia and UTF-8 scalar positions survive CRLF and combining marks" do
    source = "/// doc\r\n// note\r\n\"e\u0301🇨🇦\" x"
    assert {:ok, [doc, nl, comment, _, _, name, eof]} = Lexer.scan(source)
    assert {doc.kind, nl.text, comment.kind} == {:doc, "\r\n", :comment}
    assert {name.line, name.column, name.text} == {3, 8, "x"}
    assert name.start == byte_size(source) - 1
    assert eof.start == eof.stop and eof.stop == byte_size(source)
    assert {:ok, _} = Ternlo.parse(String.replace(@decoder, "\n", "\r\n"))
  end

  test "left associativity, multiplication, comparison and short-circuit precedence" do
    tree = expression("a - b - c * d == e || !f && g")
    assert tree.fields.op.text == "||"
    assert tree.fields.right.fields.op.text == "&&"
    cmp = tree.fields.left
    assert cmp.fields.op.text == "=="
    subtract = cmp.fields.left
    assert subtract.fields.op.text == "-"
    assert subtract.fields.left.fields.op.text == "-"
    assert subtract.fields.right.fields.op.text == "*"
  end

  test "a guard terminating with a name cannot consume the arm arrow" do
    choice = expression("match input { v if ready => v, _ => 0 }")
    [first, _] = choice.fields.arms
    assert first.fields.guard.kind == :reference
  end

  test "recovery reports separate declarations and caps cascades" do
    src = "module recovery\nfn a() { let x = }\nfn b() { 1 }\nfn c() { let y = }"
    assert {:error, [a, b]} = Ternlo.parse(src)
    assert {a.line, b.line} == {2, 4}
    assert Diagnostic.render(a, "bad.ternlo") == "bad.ternlo:2:18 P1003 expected an expression"

    assert {:error, diagnostics} =
             Ternlo.parse("module bad\n" <> String.duplicate("fn bad() { let x = }\n", 30))

    assert length(diagnostics) == 20
  end

  test "all truncated decoder prefixes produce a module or a diagnostic" do
    for n <- 0..byte_size(@decoder) do
      case Ternlo.parse(binary_part(@decoder, 0, n)) do
        {:ok, tree} -> assert tree.stop <= n
        {:error, [error | _]} -> assert error.start <= error.stop and error.stop <= n
      end
    end
  end

  test "source size, nesting and encoding errors fail before evaluation" do
    assert {:error, [%{code: "P0001"}]} = Lexer.scan(String.duplicate(" ", Lexer.max_bytes() + 1))
    assert {:error, [%{code: "P0001"}]} = Lexer.scan(String.duplicate("(", 129))
    assert {:error, [%{code: "P0002"}]} = Lexer.scan(<<255>>)
  end

  test "syntax checker deliberately accepts type-invalid but well-formed source" do
    assert {:ok, _} = Ternlo.parse("module x\npub fn bad() -> Bool { 42 }")
  end

  test "comparison and type closers differ across logical lines" do
    assert expression("a >\n  b").fields.op.text == ">"
    assert {:ok, _} = Ternlo.parse("module x\ntype Box<T> { value: List<List<T>> }\nfn f() { 1 }")
  end

  test "every fixed integer format is accepted" do
    formats =
      for sign <- ["u", "i"],
          width <- [16, 32, 64],
          order <- ["le", "be"],
          do: "#{sign}#{width}#{order}"

    for format <- ["u8", "i8" | formats] do
      assert expression("match b { <<x:#{format}>> => x, _ => 0 }").kind == :match
    end
  end

  test "longest operator and physical newlines preserve the input" do
    assert {:ok, tokens} = Lexer.scan("1..=10\n=> != .. |> -1")

    assert Enum.map(tokens, & &1.text) == [
             "1",
             "..=",
             "10",
             "\n",
             "=>",
             "!=",
             "..",
             "|>",
             "-",
             "1",
             ""
           ]
  end

  defp expression(text) do
    {:ok, tree} = Ternlo.parse("module x\nfn f() { #{text} }")
    [f] = tree.fields.items
    [expression] = f.fields.body.fields.items
    expression
  end
end
