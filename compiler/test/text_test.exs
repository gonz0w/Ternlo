defmodule Ternlo.TextTest do
  use ExUnit.Case, async: true

  @source """
  module scalar_probe
  import std.text

  pub pure fn step(s: String) -> Option<(Int, String, String)> {
      text.split_first_scalar(s)
  }

  pub pure fn pair(read: pure fn(Int) -> String) -> (Option<(Int, String, String)>, Option<(Int, String, String)>) {
      (text.split_first_scalar(read(1)), text.split_first_scalar(read(2)))
  }

  pub pure fn count(s: String, n: Int, finish: pure fn(Int) -> Int) -> Option<Int> {
      match text.split_first_scalar(s) {
          None => Some(finish(n)),
          Some((code, _, tail)) => if code == 0 { None } else { count(tail, n + 1, finish) },
      }
  }
  """

  @tag :tmp_dir
  test "the workspace advertises the same type a pure caller checks", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "probe.ternlo"), @source)
    assert {:ok, index} = Ternlo.Workspace.analyze(dir)

    signature = "std.text.split_first_scalar(String) -> Option<(Int, String, String)>"
    assert index.defs["std.text.split_first_scalar"].sig == signature
    path = Path.join(dir, "probe.ternlo")
    {offset, _} = :binary.match(@source, "split_first_scalar")

    params = %{
      "textDocument" => %{"uri" => Ternlo.Editor.uri(path)},
      "position" => Ternlo.Editor.pos(@source, offset + 1) |> JSON.encode!() |> JSON.decode!()
    }

    state = %{root: dir, buffers: %{path => @source}, indexes: %{dir => index}}
    hover = Ternlo.Editor.feature("textDocument/hover", params, state)
    assert hover.contents.value =~ signature
  end

  test "requires a text import, exactly one String and a complete Option match" do
    for {input, call, code} <- [
          {"Bytes", "text.split_first_scalar(s)", "E1001"},
          {"Secret<String>", "text.split_first_scalar(s)", "E1001"},
          {"String", "text.split_first_scalar(s, s)", "E1003"},
          {"String", "match text.split_first_scalar(s) { None => None }", "E2041"}
        ] do
      assert {:error, [%{code: ^code}]} =
               Ternlo.check("""
               module demo
               import std.text
               pure fn run(s: #{input}) -> Option<(Int, String, String)> { #{call} }
               """)
    end

    assert {:error, [%{code: "E1001"}]} =
             Ternlo.check(
               String.replace(@source, "Option<(Int, String, String)>", "Option<(Int, String)>")
             )

    assert {:error, [%{code: "E1004"}]} =
             Ternlo.check(String.replace(@source, "import std.text", ""))
  end

  test "compiled steps preserve exact scalars and suffixes, with fresh bindings and one evaluation" do
    assert {:ok, artifact} = Ternlo.compile(@source)
    boundaries = [0, 1, 127, 128, 2047, 2048, 0xD7FF, 0xE000, 0xFFFD, 0xFFFF, 0x10000, 0x10FFFF]

    samples = [
      "",
      "é",
      "e\u0301",
      "🇨🇦",
      "👩‍💻",
      List.to_string(boundaries),
      String.duplicate("A🐦é<&>", 40)
    ]

    # The oracle uses independent source strings and the standard scalar list.
    inputs = for s <- samples, do: {s, String.to_charlist(s)}

    assert {_, 0} =
             Ternlo.VM.execute([artifact], inputs, """
             Walk = fun Loop(<<>>, []) -> none = scalar_probe:step(<<>>);
                        Loop(S, [C|Cs]) ->
                            {some, {C, Head, Rest}} = scalar_probe:step(S),
                            Head = <<C/utf8>>,
                            S = <<Head/binary,Rest/binary>>,
                            Loop(Rest, Cs)
                    end,
             lists:foreach(fun({S, Cs}) -> Walk(S, Cs) end, Input),
             Read = fun(N) -> undefined = put(N, called), <<N>> end,
             {{some, {1, <<1>>, <<>>}}, {some, {2, <<2>>, <<>>}}} = scalar_probe:pair(Read),
             halt(0).
             """)
  end

  test "invalid foreign bytes fault only when visited, without disclosing the input" do
    assert {:ok, artifact} = Ternlo.compile(@source)
    bad = [<<128>>, <<192, 128>>, <<237, 160, 128>>, <<244, 144, 128, 128>>, <<226, 130>>]

    {output, status} =
      Ternlo.VM.execute([artifact], bad, """
      lists:foreach(fun(Bad) ->
        {some, {0, <<0>>, Bad}} = scalar_probe:step(<<0, Bad/binary>>),
        none = scalar_probe:count(<<0, Bad/binary>>, 0, fun(_) -> error(unexpected) end),
        {some, {97, <<"a">>, Suffix}} = scalar_probe:step(<<"a", Bad/binary>>),
        Bad = Suffix,
        try scalar_probe:step(Suffix) of _ -> error(accepted_invalid)
        catch error:invalid_utf8:Stack ->
          true = lists:all(fun({_, _, Arity, _}) -> is_integer(Arity) end, Stack),
          io:put_chars(erl_error:format_exception(error, invalid_utf8, Stack))
        end
      end, [<<128, "private-marker">> | Input]),
      halt(0).
      """)

    assert status == 0, output
    assert output =~ "invalid_utf8"
    refute output =~ "private-marker"
  end

  test "tail traversal keeps a bounded stack independent of input size and scalar width" do
    assert {:ok, artifact} = Ternlo.compile(@source)
    # Measure inside the base case, before unwinding. No growing output accumulator.
    {output, status} =
      Ternlo.VM.execute([artifact], [], """
      Finish = fun(N) ->
        {stack_size, Words} = process_info(self(), stack_size),
        put(words, Words), N
      end,
      lists:foreach(fun(Char) ->
        Sizes = [begin
          S = binary:copy(Char, N),
          {reductions, Start} = process_info(self(), reductions),
          {some, N} = scalar_probe:count(S, 0, Finish),
          {reductions, Stop} = process_info(self(), reductions),
          io:format("~p bytes/scalar ~p steps ~p words ~p reductions~n",
                    [byte_size(Char), N, get(words), Stop - Start]),
          get(words)
        end || N <- [16, 1024, 16384]],
        true = lists:max(Sizes) - lists:min(Sizes) =< 8
      end, [<<"a">>, <<16#1F426/utf8>>]),
      halt(0).
      """)

    assert status == 0, output
    if System.get_env("TERNLO_TEXT_STATS") == "1", do: IO.write(output)
  end
end
