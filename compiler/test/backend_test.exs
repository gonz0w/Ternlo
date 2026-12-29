defmodule Ternlo.BackendTest do
  use ExUnit.Case, async: true
  @moduletag :tmp_dir
  @example Path.expand("../../examples/sensors", __DIR__)
  @source File.read!(Path.join(@example, "src/wire.ternlo"))

  defp run_otp(dir, program) do
    env = for key <- ~w(ERL_AFLAGS ERL_FLAGS ERL_ZFLAGS ERL_LIBS ERL_PATH), do: {key, nil}

    {output, status} =
      System.cmd(
        "erl",
        ["+S", "2:2", "-boot", "start_clean", "-noshell", "-pa", dir, "-eval", program],
        cd: dir,
        env: env,
        stderr_to_stdout: true
      )

    assert status == 0, output
    output
  end

  defp build!(source, dir) do
    assert {:ok, artifact} = Ternlo.compile(source)
    assert <<"FOR1", _::32, "BEAM", _::binary>> = artifact.beam
    File.write!(Path.join(dir, artifact.name <> ".beam"), artifact.beam)
    artifact
  end

  test "typed decoder IR distinguishes patterns, branch values and early exits" do
    assert @source == File.read!("../fixtures/v1/valid/decoder.ternlo")
    assert {:ok, ir} = Ternlo.lower(@source)
    assert ir.name == "sensors.wire"
    assert ir.records == %{"Reading" => ["sequence", "tenths"]}
    assert [decode] = ir.functions
    assert decode.public and decode.pure and decode.fallible
    assert decode.result == {"Result", ["Reading", "FrameError"]}
    assert %{op: :success, args: %{op: :block, args: [bind, exit]}} = decode.body
    assert %{op: :bind, args: {local, choice}} = bind
    assert %{op: :match, args: {subject, [{pat, nil, _}, {_, guard, _}, _]}} = choice
    assert subject.type == "Bytes" and guard.type == "Bool"
    assert %{op: :binary, args: [{_, 8, _}, {_, 32, _}, {_, 16, [:integer, :signed, :big]}]} = pat
    assert %{op: :propagate, type: "Reading", args: operand} = exit
    assert operand.args.id == local.args.id
    {a, b} = exit.span
    assert binary_part(@source, a, b - a) == "result?"
  end

  test "M3-01 standalone sensor module returns the five specified outcomes", %{tmp_dir: dir} do
    artifact = build!(@source, dir)
    assert artifact.name == "sensors.wire"
    assert :code.is_loaded(:"sensors.wire") == false
    output = run_otp(dir, File.read!(Path.join(@example, "verify.erl")))
    assert output =~ "M3: 5/5 passed on OTP"
  end

  test "deterministic build and no module loading", %{tmp_dir: dir} do
    first = build!(@source, dir)
    assert {:ok, second} = Ternlo.compile(@source)
    assert first.beam == second.beam
    assert first.manifest == second.manifest
    assert [%{name: "decode", returns: "Result<Reading, FrameError>"}] = first.manifest.exports

    assert [%{name: "Reading", fields: [%{name: "sequence", type: "Int"}, _]}, _] =
             first.manifest.types

    assert first.manifest.beam_sha256 ==
             Base.encode16(:crypto.hash(:sha256, first.beam), case: :lower)

    assert :code.is_loaded(:"sensors.wire") == false
  end

  test "bad input is rejected before OTP compilation" do
    assert {:error, [%{code: "E1001"}]} =
             Ternlo.compile("module bad\npub fn main() -> Int { false }")

    assert {:error, [%{code: "P1001"}]} = Ternlo.compile("!")
    assert {:error, [%{code: "B1001"}]} = Ternlo.compile("module x\nfn module_info() { 1 }")
  end

  test "guards are ordinary branches, including faults, and the next arm sees its own bindings",
       %{tmp_dir: dir} do
    source = """
    module testguards
    pure fn divides(n: Int) -> Bool { 10 / n > 1 }
    pub pure fn classify(n: Int) -> Int {
        match n {
            a if a < 0 => -1,
            a if divides(a) => a,
            a => a + 100,
        }
    }
    """

    build!(source, dir)

    run_otp(dir, """
    (-1) = testguards:classify(-2),
    2 = testguards:classify(2),
    110 = testguards:classify(10),
    {'EXIT',{badarith,_}} = (catch testguards:classify(0)),
    false = erlang:function_exported(testguards,divides,1),
    halt().
    """)
  end

  test "records use declared layout and source evaluation order, ? exits only the current function",
       %{tmp_dir: dir} do
    source = """
    module flow
    pub type Problem { Rejected }
    pub type Pair { first: Int, second: Int }
    pure fn maybe(n: Int) -> Result<Int,Problem> {
        if n < 0 { Err(Rejected) } else { Ok(n) }
    }
    pub pure fn pair(n: Int) -> Pair ! Problem {
        Pair(second: maybe(n)?, first: 100 / (n + 1))
    }
    pub pure fn first(n: Int) -> Int ! Problem {
        let data = pair(n)?
        data.first
    }
    pub pure fn recover(n: Int) -> Int {
        match first(n) { Ok(i) => i, Err(_) => 0 }
    }
    """

    build!(source, dir)

    run_otp(dir, """
    {ok,{'Pair',25,3}} = flow:pair(3),
    {error,'Rejected'} = flow:pair(-1),
    {ok,25} = flow:first(3),
    0 = flow:recover(-1),
    halt().
    """)
  end

  test "dynamic lengths, signed fields, little endian and binary tails", %{tmp_dir: dir} do
    source =
      File.read!("../fixtures/v1/valid/binary.ternlo")
      |> String.replace("fn read(data)", "pub fn read(data: Bytes) -> Option<Bytes>")

    build!(source, dir)

    run_otp(dir, """
    {some,<<9,8>>} = 'samples.binary':read(<<2,0,9,8,7>>),
    none = 'samples.binary':read(<<3,0,1>>),
    none = 'samples.binary':read(<<>>),
    halt().
    """)
  end

  test "pipeline lowering marks tail calls and preserves arithmetic and short circuiting", %{
    tmp_dir: dir
  } do
    source = """
    module arithmetic
    const ONE: Int = 1
    pub pure fn count(n: Int, acc: Int) -> Int {
        if n <= 0 { acc } else { (n - ONE) |> count(acc + 1) }
    }
    pub pure fn check(n: Int) -> Bool { n != 0 && 10 / n > 1 }
    pub pure fn remainder(n: Int) -> Int { n % 3 }
    pub pure fn raw() -> Bytes { bytes [0, 255, 1] }
    pub pure fn unit() -> Unit { let _ = 12 }
    """

    %{ir: ir} = build!(source, dir)
    [fun | _] = ir.functions
    [%{op: :branch, args: {_, _, otherwise}}] = fun.body.args
    assert [%{op: :block, args: [first, second, call]}] = otherwise.args
    assert first.op == :bind and second.op == :bind
    assert %{op: :call, args: {"count", [_, _], true}} = call

    run_otp(dir, """
    1000000 = arithmetic:count(1000000,0),
    false = arithmetic:check(0),
    true = arithmetic:check(2),
    -1 = arithmetic:remainder(-7),
    <<0,255,1>> = arithmetic:raw(),
    unit = arithmetic:unit(),
    halt().
    """)
  end
end
