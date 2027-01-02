defmodule Ternlo.ActorsTest do
  use ExUnit.Case, async: true
  alias Ternlo.{Project, VM}
  @moduletag :tmp_dir
  @monitor Path.expand("../../examples/monitor", __DIR__)
  @counter """
  module app.counter
  pub actor Counter {
      state total: Int = 0
      on Add(n: Int) { next(total + n) }
      ask Read() -> Int { reply(total, total) }
  }
  pub supervisor Tree {
      strategy: OneForOne
      capacity: 2
      max_restarts: 2
      within: 5s
      child counter: Counter = Counter()
  }
  """

  defp reject(source, code) do
    assert {:error, [%{code: ^code}]} = Ternlo.check(source)
  end

  test "M5-01 protocol rejects the wrong message, mode, arity and payload" do
    for {body, code} <- [
          {"c.send(Other(1))", "E5002"},
          {"c.send(Read())", "E5002"},
          {"c.ask(Add(1), Deadline.after_ms(25))", "E5002"},
          {"c.send(Add())", "E1003"},
          {"c.send(Add(true))", "E1001"}
        ] do
      reject(@counter <> "fn bad(c: Counter) { #{body} }", code)
    end

    reject(@counter <> "fn bad(c: Counter) {\nc.send(Add(1))\n()\n}", "E3001")
    reject(@counter <> "pure fn bad(c: Counter) { c.send(Add(1)) }", "E2001")
  end

  test "handlers check all state transitions and message boundaries" do
    for {before_text, after_text, code} <- [
          {"next(total + n)", "if n > 0 { next(n) } else { () }", "E5001"},
          {"next(total + n)", "next(false)", "E1001"},
          {"reply(total, total)", "next(total)", "E5001"},
          {"reply(total, total)", "reply(true,total)", "E1001"},
          {"n: Int", "n: Secret<String>", "E5005"},
          {"n: Int", "n: List<Output>", "E5005"},
          {"n: Int", "n: pure fn(Int) -> Int", "E5005"},
          {"n: Int", "n: Result<Int,Bool>", "E5005"},
          {"n: Int", "n: Int = 1", "E5002"}
        ] do
      reject(String.replace(@counter, before_text, after_text), code)
    end
  end

  test "supervisor policy validates settings, child names and budget" do
    for change <- ["capacity: 0", "capacity: 1025", "unknown: 5", "within: 2s", ""] do
      assert {:error, _} = Ternlo.check(String.replace(@counter, "capacity: 2", change))
    end

    reject(String.replace(@counter, "OneForOne", "Random"), "E5004")
    reject(String.replace(@counter, "5s", "1ms"), "E5004")
    reject(String.replace(@counter, "= Counter()", "= Tree()"), "E5004")
    reject(@counter <> "fn bad(t: Tree) { t.resolve(absent) }", "E5004")
    reject(String.replace(@counter, "pub actor", "actor"), "E1007")
  end

  test "M5-04 asks require a real deadline, clock and output require an effect" do
    reject(@counter <> "fn bad(c: Counter) { c.ask(Read()) }", "E5003")
    reject(@counter <> "fn bad(c: Counter) { c.ask(Read(), 10) }", "E1001")
    reject(@counter <> "pure fn bad() { Deadline.after_ms(1) }", "E2001")
    reject(@counter <> "pure fn bad(g: Grants) { g.output.line(\"x\") }", "E2001")
    reject(@counter <> "fn bad(g: Grants) { \"{g.output}\" }", "S1002")
    reject(@counter <> "fn bad() { Grants() }", "E1004")
  end

  test "complete typed counter, closed tree, qualified errors and grant denial" do
    source =
      @counter <>
        """
        pub fn main(g: Grants) -> Unit ! CallError {
            let t = g.supervisor.start(Tree())?
            let c = t.resolve(counter)?
            c.send(Add(42))?
            let n = c.ask(Read(), Deadline.after_ms(1000))?
            t.close()?
            match c.ask(Read(), Deadline.after_ms(1000)) {
                Err(CallError.Unavailable) => g.output.line("closed at {n}")?,
                Err(CallError.TimedOut) => (),
                Err(CallError.Denied) => (),
                Err(CallError.InvalidPolicy) => (),
                Err(CallError.Overloaded) => (),
                Ok(_) => (),
            }
        }
        """

    assert {:ok, a} = Ternlo.compile(source)

    for scopes <- [[], ["supervisor"], ["output"]] do
      assert {"Grant denied\n", 1} = VM.run([a], scopes)
    end

    assert {"closed at 42\n", 0} = VM.run([a], ["supervisor", "output"])
    assert {_, 1} = VM.run([a, a], ["supervisor", "output"])
  end

  test "a delayed reply from a dead generation cannot satisfy a later ask" do
    source =
      @counter <>
        """
        pub fn launch(g: SupervisorGrant) -> Tree ! CallError { g.start(Tree())? }
        """

    assert {:ok, artifact} = Ternlo.compile(source)
    {log, status} = VM.execute([artifact], [], File.read!("test/schedules/generation.erl"))
    assert status == 0, log
    assert log =~ "old=7 new=0 stale=unavailable"
  end

  test "M5-02/03/05 clean OTP verifies restart, contention, expiration and revocation", %{
    tmp_dir: dir
  } do
    files = Path.wildcard(Path.join(@monitor, "src/*.ternlo"))
    assert {:ok, modules} = Project.check(Map.new(files, &{&1, File.read!(&1)}))
    assert {:ok, artifacts} = Project.compile(modules)
    for a <- artifacts, do: File.write!(Path.join(dir, a.name <> ".beam"), a.beam)
    Ternlo.VM.copy_runtime(dir)
    script = File.read!(Path.join(@monitor, "verify.erl"))
    env = for key <- ~w(ERL_AFLAGS ERL_FLAGS ERL_ZFLAGS ERL_LIBS ERL_PATH), do: {key, nil}

    {log, status} =
      System.cmd(
        "erl",
        ["+S", "2:2", "-boot", "start_clean", "-noshell", "-pa", dir, "-eval", script],
        cd: dir,
        env: env,
        stderr_to_stdout: true
      )

    assert status == 0, log
    assert log =~ "west: 30 C (sequence 8)"
    assert log =~ "east: 34 C (sequence 9)"
    assert log =~ "PASS revocation and shutdown"
    refute log =~ "must never print"
  end
end
