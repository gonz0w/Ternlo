defmodule Ternlo.CheckerTest do
  use ExUnit.Case, async: true

  @decoder File.read!("../fixtures/v1/valid/decoder.ternlo")
  @guards File.read!("../fixtures/v1/valid/guards.ternlo")
  @binary File.read!("../fixtures/v1/valid/binary.ternlo")
  @errors File.read!("../fixtures/v1/semantic/errors.ternlo")
  @base """
  module demo
  type Problem { Failed, Timeout }
  fn save() -> Unit ! Problem { () }
  fn effect() -> Bool { true }
  pure fn valid(x: Int) -> Bool { x > 0 }
  """

  defp accept(source) do
    assert {:ok, checked} = Ternlo.check(source)
    checked
  end

  defp reject(source, code) do
    assert {:ok, _} = Ternlo.parse(source)
    assert {:error, [error]} = Ternlo.check(source)
    assert error.code == code, error.message
    assert error.stop > error.start and error.stop <= byte_size(source)
    error
  end

  test "M2-01 nominal record fields, completed function signature and source location" do
    checked = accept(@decoder)

    assert %{args: ["Bytes"], pure: true, result: {"Result", ["Reading", "FrameError"]}} =
             checked.functions["decode"]

    bad = String.replace(@decoder, "sequence: seq", "sequence: true")
    error = reject(bad, "E1001")
    assert binary_part(bad, error.start, error.stop - error.start) == "true"
    assert error.message =~ "expected Int"
  end

  test "M2-02 byte patterns require a fallback" do
    reject(String.replace(@decoder, "_ => Err(Malformed),", ""), "E2041")
  end

  test "M2-03 an ordinary function in a guard fails even inside an ordinary function" do
    accept(@guards)
    bad = String.replace(@guards, "if ready", "if log()") <> "\nfn log() -> Bool { true }"
    reject(bad, "E2001")
  end

  test "M2-04 a bound Result can't disappear" do
    reject(String.replace(@decoder, "result?", "()"), "E3001")
    reject(String.replace(@decoder, "result?", "Reading(sequence: 0, tenths: 0)"), "E3001")
  end

  test "M2-05 propagation checks the declared error type" do
    accept(@errors)
    reject(String.replace(@errors, "Unit ! Error", "Unit ! Other"), "E1001")
  end

  test "M2-06 sizes refer only to earlier unsigned fields" do
    accept(@binary)
    reject(String.replace(@binary, "bytes(len)", "bytes(missing)"), "E2101")
    reject(String.replace(@binary, "len:u16le", "len:i16le"), "E2101")
  end

  test "scope, nominal records, inferred private calls and typed recursion" do
    accept(
      @base <>
        """
        type Entry { n: Int }
        fn one() -> Int { identity(Entry(n: 1)).n }
        fn flag() -> Bool { identity(false) }
        fn identity(x) { x }
        pure fn recur(i: Int) -> Int { if i == 0 { 1 } else { recur(i - 1) } }
        """
    )

    reject(@base <> "type A { n: Int }\ntype B { n: Int }\nfn f() -> A { B(n: 1) }", "E1001")
  end

  test "nested constructors and payload combinations" do
    accept(
      @base <>
        """
        type Choice { Pair(Bool, Bool), Skip }
        pure fn f(x: Choice) -> Int {
          match x { Pair(true, _) => 1, Pair(false, true) => 2, Pair(false, false) => 3, Skip => 4 }
        }
        """
    )

    accept(
      @base <>
        "fn f(x: Option<Bool>) -> Int { match x { Some(true) => 0, Some(false) => 1, None => 2 } }"
    )

    reject(
      @base <> "fn f(x: Option<Bool>) -> Int { match x { Some(true) => 0, None => 1 } }",
      "E2041"
    )
  end

  test "handling, transfer and forwarding are valid" do
    accept(
      @base <>
        """
        fn handle(r: Result<Unit,Problem>) -> Unit {
          match r { Ok(()) => (), Err(_) => () }
        }
        fn caller() -> Unit { handle(save()) }
        fn forward() -> Result<Unit,Problem> { let r = save()
          r }
        fn branches(b: Bool) -> Unit ! Problem {
          let r = save()
          if b { r? } else { handle(r) }
        }
        """
    )
  end

  test "branch coverage never relies on a guard or a short-circuited operand" do
    reject(
      @base <> "fn f(x: Problem) { match x { Failed if true => (), Timeout => () } }",
      "E2041"
    )

    reject(
      @base <>
        """
        fn consume(r: Result<Unit,Problem>) -> Bool { match r { Ok(_) => true, Err(_) => false } }
        fn f(b: Bool) -> Bool {
          let r = save()
          b && consume(r)
        }
        """,
      "E3001"
    )
  end

  test "reference locations use Unicode scalar columns" do
    source = @base <> "fn f() { if \"é\" == \"é\" { missing } else { 0 } }"
    d = reject(source, "E1004")
    assert {d.line, d.column} == {6, 26}
  end

  test "a later argument cannot abandon an earlier pending Result" do
    reject(
      @base <>
        """
        fn handle(r: Result<Unit,Problem>, value: Unit) -> Unit {
            match r { Ok(_) => (), Err(_) => () }
        }
        fn f() -> Unit ! Problem { handle(save(), save()?) }
        """,
      "E3001"
    )
  end

  test "wildcards cannot mask a partially enumerated closed variant" do
    reject(@base <> "fn f(x: Problem) { match x { Failed => 1, _ => 0 } }", "E2041")

    reject(
      @base <>
        "fn f(x: Option<Problem>) { match x { Some(Failed) => 1, Some(_) => 2, None => 0 } }",
      "E2041"
    )
  end

  test "unconstrained locals require type evidence" do
    reject(@base <> "fn f() { let unused = None }", "E1006")
    accept(@base <> "fn f() { let unused: Option<Int> = None }")
  end

  test "public signatures and fields cannot expose a private type" do
    reject(@base <> "pub fn f(x: Option<Problem>) -> Unit { () }", "E1007")
    reject(@base <> "pub type Public { error: Problem }", "E1007")
    reject(@base <> "pub type Public { Wrap(Problem) }", "E1007")
  end

  test "the CLI example points at the original pending binding" do
    source = File.read!("../fixtures/v1/semantic/unhandled.ternlo")
    error = reject(source, "E3001")
    assert {error.line, error.column} == {10, 9}
  end

  test "recursive data and embedded Results have bounded ownership analysis" do
    accept(
      @base <>
        "type Chain { End, Link(Int,Chain) }\nfn count(c: Chain) -> Int { match c { End => 0, Link(_,tail) => 1 + count(tail) } }"
    )

    reject(
      @base <>
        "type Wrapper { job: Result<Unit,Problem> }\nfn f() { let _ = Wrapper(job: save()) }",
      "E3001"
    )

    reject(@base <> "const BAD: Result<Unit,Problem> = Err(Failed)", "E3001")
  end

  test "syntax failures pass through unchanged" do
    assert Ternlo.check("module !") == Ternlo.parse("module !")
  end

  for {reason, body, code} <- [
        {"undefined type", "fn f(x: Mystery) { x }", "E1004"},
        {"undefined local", "fn f() { missing }", "E1004"},
        {"unbound call", "fn f() { missing() }", "E1004"},
        {"duplicate declaration", "fn save() { 1 }", "E1002"},
        {"duplicate parameter", "fn f(n,n) { n }", "E1002"},
        {"duplicate field", "type T { a: Int, a: Int }", "E1002"},
        {"shadowing", "fn f(x) { let x = 2 }", "E1002"},
        {"reference outside arm", "fn f(x: Option<Int>) { match x { Some(a) => a, None => a } }",
         "E1004"},
        {"private recursion", "fn f(n) { f(n) }", "E1003"},
        {"public missing type", "pub fn f(n) -> Int { n }", "E1003"},
        {"missing argument", "fn f() { valid() }", "E1003"},
        {"invalid argument", "fn f() { valid(false) }", "E1001"},
        {"unknown field", "type X { a: Int }\nfn f(x: X) { x.b }", "E1004"},
        {"duplicate supplied field", "type X { a: Int }\nfn f() { X(a: 1, a: 2) }", "E1003"},
        {"missing record field", "type X { a: Int }\nfn f() { X() }", "E1003"},
        {"non-Boolean guard", "fn f(x: Int) { match x { a if a => 1, _ => 2 } }", "E1001"},
        {"mismatched branches", "fn f() { if true { true } else { 1 } }", "E1001"},
        {"inconsistent arms", "fn f(b: Bool) { match b { true => 1, false => false } }", "E1001"},
        {"unreachable arm", "fn f(b: Bool) { match b { _ => 1, true => 2 } }", "E2042"},
        {"repeated literal", "fn f(x: Int) { match x { 1 => 1, 01 => 2, _ => 3 } }", "E2042"},
        {"impure invocation", "pure fn f() -> Bool { effect() }", "E2001"},
        {"constant user call", "const VALUE: Bool = valid(1)", "E2002"},
        {"nonfallible propagation", "fn f() { save()? }", "E3002"},
        {"invalid operand", "fn f() -> Int ! Problem { 7? }", "E1001"},
        {"discard", "fn f() { save()\n () }", "E3001"},
        {"wildcard", "fn f() { let _ = save() }", "E3001"},
        {"ignored parameter", "fn f(r: Result<Unit,Problem>) { () }", "E3001"},
        {"one branch", "fn f(b: Bool) -> Unit ! Problem { let r = save()\n if b { r? } }",
         "E3001"},
        {"early exit", "fn f() -> Unit ! Problem { let r = save()\n save()?\n r? }", "E3001"},
        {"generic drop", "fn ignore(x) { () }\nfn f() { ignore(save()) }", "E3001"},
        {"nested discard", "fn f() { let _ = Some(save()) }", "E3001"},
        {"wrong data", "fn f(i: Int) { match i { <<>> => 0, _ => 1 } }", "E1001"},
        {"unsigned overflow", "fn f(b) { match b { <<256:u8>> => 1, _ => 0 } }", "E2102"},
        {"signed overflow", "fn f(b) { match b { <<-129:i8>> => 1, _ => 0 } }", "E2102"},
        {"duplicate payload binding", "fn f(b) { match b { <<x:u8,x:u8>> => x, _ => 0 } }",
         "E1002"},
        {"refutable let", "fn f(x) { let Some(n) = x }", "E2044"},
        {"ambiguous type", "fn f() { None }", "E1006"}
      ] do
    test "rejects #{reason}" do
      reject(@base <> unquote(body), unquote(code))
    end
  end
end
