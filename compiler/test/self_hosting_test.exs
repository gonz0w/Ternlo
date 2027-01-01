defmodule Ternlo.SelfHostingTest do
  use ExUnit.Case
  @moduletag :tmp_dir
  @source Path.join(__DIR__, "self_hosting/capabilities.ternlo")

  test "trusted compiler probes run on stock OTP without loading into the bootstrap", %{
    tmp_dir: dir
  } do
    assert {:ok, artifact} = Ternlo.compile(File.read!(@source))
    assert artifact.name == "audit.capabilities"
    assert <<"FOR1", _::32, "BEAM", _::binary>> = artifact.beam
    assert :code.is_loaded(:"audit.capabilities") == false
    File.write!(Path.join(dir, artifact.name <> ".beam"), artifact.beam)

    program = """
    M = 'audit.capabilities',
    [] = M:offsets(<<>>),
    [{65,0},{233,1},{128038,3},{101,7},{769,8}] =
      M:offsets(<<65,233/utf8,128038/utf8,101,769/utf8>>),
    -1 = M:first_byte(<<>>),
    195 = M:first_byte(<<195>>),
    255 = M:first_byte(<<255,0>>),
    7 = M:tree(),
    {<<"P0003">>,7,7,2,1} = M:problem(<<47,47,32,233/utf8,13,10>>),
    {<<"P0003">>,4,4,1,4} = M:problem(<<34,233/utf8,34>>),
    io:format("ok"), halt().
    """

    assert {"ok", 0} =
             System.cmd(
               "erl",
               ["+S", "2:2", "-boot", "start_clean", "-noshell", "-pa", dir, "-eval", program],
               cd: dir,
               env: [{"ERL_CRASH_DUMP_SECONDS", "0"} | Ternlo.Backend.clean_env()],
               stderr_to_stdout: true
             )

    refute :code.is_loaded(:"audit.capabilities")
  end

  test "reference locations use bytes and scalar columns" do
    assert {:error, [%{code: "P0003", start: 4, stop: 4, line: 1, column: 4}]} =
             Ternlo.Lexer.scan(~s("é"$))

    assert {:error, [error]} = Ternlo.Lexer.scan("// é\r\n$")

    assert {error.code, error.start, error.stop, error.line, error.column} ==
             {"P0003", 7, 7, 2, 1}

    assert {:error, [%{code: "P0002", start: 1, line: 1, column: 2}]} =
             Ternlo.Lexer.scan(<<32, 0xC3>>)
  end

  test "the scalar primitive does not accept raw source bytes" do
    assert {:error, [%{code: "E1001"}]} =
             Ternlo.check("""
             module audit.raw
             import std.text
             pure fn first(s: Bytes) -> Option<(Int, String, String)> { text.split_first_scalar(s) }
             """)
  end
end
