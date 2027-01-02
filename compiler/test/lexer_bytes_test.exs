defmodule Ternlo.LexerBytesTest do
  use ExUnit.Case
  alias Ternlo.Lexer
  @source Path.join(__DIR__, "../ops/self_hosting/utf8.ternlo")

  # Indices come from a cursor over the same immutable source. Validate
  # only the selected text so later errors cannot mask the current token.
  defp slice(source, i, j) when 0 <= i and i <= j and j <= byte_size(source) do
    part = binary_part(source, i, j - i)

    cond do
      i == j and i < byte_size(source) and :binary.at(source, i) in 128..191 -> :error
      String.valid?(part) -> {:ok, part}
      true -> :error
    end
  end

  defp slice(_, _, _), do: :error

  setup_all do
    assert {:ok, artifact} = Ternlo.compile(File.read!(@source))
    %{artifact: artifact}
  end

  defp run(artifact, data, code) do
    {output, status} =
      Ternlo.VM.execute([artifact], data, "M = 'lexer.utf8', " <> code <> ", halt().")

    assert status == 0, output
    assert output == ""
  end

  test "probe imports only arithmetic and module metadata", %{artifact: a} do
    assert {:ok, {:"lexer.utf8", [imports: calls]}} = :beam_lib.chunks(a.beam, [:imports])

    for call <- calls do
      assert call in [
               {:erlang, :*, 2},
               {:erlang, :+, 2},
               {:erlang, :-, 2},
               {:erlang, :get_module_info, 1},
               {:erlang, :get_module_info, 2}
             ]
    end

    refute :code.is_loaded(:"lexer.utf8")
  end

  test "one scalar preserves an arbitrary suffix and rejects malformed prefixes", %{artifact: a} do
    edges = [0, 1, 127, 128, 2047, 2048, 0xD7FF, 0xE000, 0xFFFF, 0x10000, 0x10FFFF]
    valid = for c <- edges, do: <<c::utf8>>
    truncated = for s <- valid, n <- 1..3, n < byte_size(s), do: binary_part(s, 0, n)

    bad =
      truncated ++
        [
          <<128>>,
          <<192, 128>>,
          <<224, 159, 191>>,
          <<237, 160, 128>>,
          <<240, 143, 191, 191>>,
          <<244, 144, 128, 128>>,
          <<245, 128, 128, 128>>,
          <<255>>,
          <<194, 65>>,
          <<225, 128, 65>>,
          <<241, 128, 128, 65>>
        ]

    for bytes <- bad do
      assert {:error, [%{code: "P0002", start: 1, column: 2}]} = Lexer.scan(" " <> bytes)
    end

    assert {:error, [%{code: "P0003", start: 0}]} = Lexer.scan(<<36, 255>>)

    run(a, {valid, bad}, """
    {Valid,Bad} = Input,
    'End' = M:step(<<>>),
    lists:foreach(fun(<<C/utf8>> = S) ->
      N = byte_size(S),
      {'Scalar',C,N,<<255>>} = M:step(<<S/binary,255>>)
    end, Valid),
    lists:foreach(fun(B) ->
      'Invalid' = M:step(B),
      {error,1} = M:walk(<<32,B/binary>>)
    end, Bad),
    {'Scalar',36,1,<<255>>} = M:step(<<36,255>>)
    """)
  end

  test "cursor and host slices agree with reference spans", %{artifact: a} do
    samples = ["", "abc + 1", "// é🐦\r\n\"é\"", "x\n// 中"]

    cases =
      for source <- samples do
        {:ok, tokens} = Lexer.scan(source)
        for t <- tokens, do: assert(slice(source, t.start, t.stop) == {:ok, t.text})

        spans =
          for t <- tokens do
            count = fn n -> length(String.to_charlist(binary_part(source, 0, n))) end
            {count.(t.start), count.(t.stop), t.text}
          end

        {source, String.to_charlist(source), spans}
      end

    for i <- 1..3 do
      assert :error == slice("🐦", 0, i)
      assert :error == slice("🐦", i, i)
      assert :error == slice("🐦", i, 4)
    end

    assert :error == slice(<<255>>, 0, 1)
    assert {:ok, "a"} == slice(<<97, 255>>, 0, 1)
    for {i, j} <- [{-1, 0}, {1, 0}, {0, 2}], do: assert(:error == slice("a", i, j))

    run(a, cases, """
    Walk = fun Loop(<<>>,[],Pos) -> 'End' = M:step(<<>>), [Pos];
               Loop(S,[C|Cs],Pos) ->
                 {'Scalar',C,N,R} = M:step(S),
                 <<C/utf8>> = binary:part(S,0,N),
                 [Pos|Loop(R,Cs,Pos+N)]
           end,
    lists:foreach(fun({S,Cs,Spans}) ->
      Offsets = list_to_tuple(Walk(S,Cs,0)),
      lists:foreach(fun({I,J,Text}) ->
        Start = element(I+1,Offsets),
        Stop = element(J+1,Offsets),
        Text = binary:part(S,Start,Stop-Start)
      end,Spans)
    end,Input)
    """)
  end

  test "host bounds raw bytes before scanning", %{artifact: a} do
    n = Lexer.max_bytes()
    full = :binary.copy(" ", n)
    assert {:ok, [%{start: ^n}]} = Lexer.scan(full)
    assert {:error, [%{code: "P0001", start: 0}]} = Lexer.scan(full <> <<255>>)

    run(a, {full, n}, """
    {Full,N} = Input,
    Scan = fun(S) when byte_size(S) > N -> too_large;
              (S) -> M:walk(S)
           end,
    {ok,N} = Scan(Full),
    too_large = Scan(<<Full/binary,255>>)
    """)
  end
end
