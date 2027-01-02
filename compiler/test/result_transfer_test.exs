defmodule Ternlo.ResultTransferTest do
  use ExUnit.Case
  alias Ternlo.BootstrapLexer

  @base """
  module transfer
  pub type Problem { Failed }
  type Envelope { pair: (Result<Int,Problem>, Int) }
  type Other { Different }
  type Box { job: Result<Int,Problem>, tag: Int }
  pure fn save(ok: Bool) -> Result<Int,Problem> {
      if ok { Ok(7) } else { Err(Failed) }
  }
  pure fn consume(r: Result<Int,Problem>) -> Unit {
      match r { Ok(_) => (), Err(_) => () }
  }
  """

  @good """
  pure fn forward(p: (Result<Int,Problem>, Int)) -> (Result<Int,Problem>, Int) { p }
  pub pure fn run(ok: Bool) -> Int ! Problem {
      let pair = forward((save(ok), 3))
      let (r, n) = pair
      let nested = (Box(job: r, tag: n), 2)
      let (Box(job: job, tag: tag), extra) = nested
      job? + tag + extra
  }
  pub pure fn early(ok: Bool) -> Int ! Problem {
      let (n, r) = (save(ok)?, save(true))
      n + r?
  }
  pub pure fn unpack(ok: Bool) -> Int ! Problem {
      let Envelope(pair: (r, n)) = Envelope(pair: (save(ok), 4))
      r? + n
  }
  pub pure fn ordered(ok: Bool) -> Int ! Problem {
      let Box(job: r, tag: n) = Box(tag: save(ok)?, job: save(true))
      n + r?
  }
  pub pure fn select(ok: Bool) -> Int {
      match (save(ok), 2) {
          (Ok(n), offset) => n + offset,
          (Err(_), offset) => offset,
      }
  }
  pub pure fn branch(ok: Bool) -> Unit {
      let jobs = (save(ok), save(true))
      let (a, b) = jobs
      if ok { consume(a) } else { consume(a) }
      consume(b)
  }
  """

  defp compare(cases) do
    for mode <- ["elixir", "ternlo"] do
      BootstrapLexer.with_lexer(mode, fn ->
        for {body, expected} <- cases do
          case Ternlo.check(@base <> body) do
            {:ok, _} ->
              assert expected == :ok, body

            {:error, [d]} ->
              assert d.code == expected, inspect({body, d})
              {d.code, d.start, d.stop, d.line, d.column}
          end
        end
      end)
    end
    |> then(fn [a, b] -> assert a == b end)
  end

  test "nested fields transfer to the recipient and can be propagated or handled" do
    compare([{@good, :ok}])
  end

  test "no pending field may disappear during construction or destructuring" do
    cases =
      for expr <- [
            "(save(ok), 3)",
            "Box(job: save(ok), tag: 3)",
            "let Envelope(pair: (_, n)) = Envelope(pair: (save(ok), 4))",
            "let (a,b) = (save(ok), save(true))\nlet n = a?\nconsume(b)",
            "let (_, n) = (save(ok), 3)",
            "let pair = (save(ok), 3)\nlet _ = pair",
            "let box = Box(job: save(ok), tag: 3)\nlet n = box.tag",
            "let (r,n) = (save(true), save(false)?)\nconsume(r)",
            "let (r, n) = (save(ok), 3)",
            "let (_, n) = (Box(job: save(ok), tag: 1), 3)",
            "let Box(tag: n, ..) = Box(job: save(ok), tag: 1)",
            "let Box(job: _, tag: n) = Box(job: save(ok), tag: 1)",
            "let (r, n) = (save(ok), save(ok)?)\nconsume(r)",
            "let Box(job: r, tag: n) = Box(job: save(ok), tag: save(ok)?)\nconsume(r)",
            "let (r, n) = (save(ok), 3)\nif ok { consume(r) } else { () }",
            "let (r, n) = (save(ok), 3)\nlet _ = [r]",
            "let (r, n) = (save(ok), 3)\nlet _ = (r, n)"
          ] do
        {"pure fn bad(ok: Bool) -> Unit ! Problem { #{expr}\n() }", "E3001"}
      end

    compare([
      {"pure fn bad() -> Int ! Other { let (r,n) = (save(true),1)\nr? }", "E1001"} | cases
    ])
  end

  test "invoking a callback cannot discard pending siblings in its receiver" do
    declarations = """
    type Holder { jobs: (Result<Int,Problem>, Int), cb: pure fn(Int) -> Int }
    type Plain { n: Int, cb: pure fn(Int) -> Int }
    pure fn ident(n: Int) -> Int { n }
    """

    discard =
      declarations <>
        "pure fn bad(ok: Bool) -> Int { Holder(jobs: (save(ok), 1), cb: ident).cb(42) }"

    exit =
      declarations <>
        "pure fn bad(ok: Bool) -> (Result<Int,Problem>, Int) ! Problem { (save(true), Plain(n: save(ok)?, cb: ident).cb(42)) }"

    compare([
      {declarations <> "pure fn good() -> Int { Plain(n: 0, cb: ident).cb(42) }", :ok},
      {exit, "E3001"},
      {discard, "E3001"},
      {String.replace(discard, "cb", "value"), "E3001"}
    ])
  end

  test "both normal and propagated exits execute on a clean VM" do
    assert {:ok, artifact} = Ternlo.compile(@base <> @good)

    assert {_, 0} =
             Ternlo.VM.execute([artifact], [], """
             {ok,12} = transfer:run(true),
             {error,'Failed'} = transfer:run(false),
             {ok,14} = transfer:early(true),
             {error,'Failed'} = transfer:early(false),
             {ok,11} = transfer:unpack(true),
             {error,'Failed'} = transfer:unpack(false),
             {ok,14} = transfer:ordered(true),
             {error,'Failed'} = transfer:ordered(false),
             9 = transfer:select(true),
             2 = transfer:select(false),
             unit = transfer:branch(true),
             unit = transfer:branch(false),
             halt().
             """)
  end
end
