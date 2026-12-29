defmodule Ternlo.EventCodecTest do
  use ExUnit.Case
  @app Path.expand("../../examples/durable", __DIR__)

  defp run_vm(input, code) do
    modules = Ternlo.CLI.compile(Path.join(@app, "audit"))
    {log, status} = Ternlo.VM.execute(modules, input, code)
    assert status == 0, log
  end

  defp fixture(v) do
    Path.join(@app, "fixtures/debit-v#{v}.json") |> File.read!() |> String.trim_trailing()
  end

  test "upgrade reserved debit without losing the hold or writer revision" do
    run_vm({fixture(1), fixture(2)}, """
    {Old,New}=Input,
    {ok,E}='warehouse.events':decode(Old),
    {ok,E}='warehouse.events':decode(New),
    {ok,New}='warehouse.events':encode(E),
    {some,{90,10}}='warehouse.audit':recover_encoded(1,{5,{100,0}},[Old],6),
    halt(0).
    """)
  end

  test "check typed writes, schema identity and migration dispatch" do
    run_vm(fixture(2), """
    {ok,Event}='warehouse.events':decode(Input),
    {error,'InvalidRequest'}='warehouse.events':encode(setelement(2,Event,0)),
    {error,'InvalidRequest'}='warehouse.events':encode(setelement(7,Event,{'Reserve',0})),
    {error,'InvalidRequest'}='std.event':encode(<<>>,1,'JNull'),
    {error,'InvalidRequest'}='std.event':encode(<<"s">>,0,'JNull'),
    {error,'InvalidRequest'}='std.event':decode(Input,<<"other">>,fun(_,_) -> error(unexpected_dispatch) end),
    {ok,Other}='std.event':encode(<<"other">>,3,{'JInt',5}),
    {ok,8}='std.event':decode(Other,<<"other">>,fun(V,{'JInt',N}) -> {ok,V+N} end),
    halt(0).
    """)
  end

  test "all historic phases migrate, round trip and replay with no database" do
    rows =
      File.read!(Path.expand("../measurements/m18/recovery.json", __DIR__))
      |> JSON.decode!()
      |> get_in(["audit", "events"])

    streams =
      for {depot, stock} <- [{1, 57}, {2, 99}, {3, 105}] do
        pairs =
          for r <- rows, r["depot"] == depot do
            header = Enum.map(~w(depot seq key worker format), &Map.fetch!(r, &1))
            old = header ++ Enum.map(~w(phase delta hold_delta), &Map.fetch!(r, &1))

            tag =
              if r["phase"] == "debit" and r["hold_delta"] > 0, do: "reserve", else: r["phase"]

            units = max(abs(r["delta"]), abs(r["hold_delta"]))

            {JSON.encode!(["warehouse.stock", 1, old]),
             JSON.encode!(["warehouse.stock", 2, header ++ [[tag, units]]])}
          end

        {depot, stock, pairs}
      end

    run_vm(streams, """
    lists:foreach(fun({Depot,Stock,Pairs}) ->
      lists:foreach(fun({Old,New}) ->
        {ok,E}='warehouse.events':decode(Old),
        {ok,New}='warehouse.events':encode(E),
        {ok,E}='warehouse.events':decode(New)
      end,Pairs),
      {V1,V2}=lists:unzip(Pairs),
      lists:foreach(fun(Wires) ->
        {some,{Stock,0}}='warehouse.audit':recover_encoded(Depot,{0,{100,0}},Wires,length(Wires))
      end,[V1,V2])
    end,Input),halt(0).
    """)
  end

  test "reject invalid envelopes, variants, amounts and mixed histories atomically" do
    wrap = fn payload -> JSON.encode!(["warehouse.stock", 2, payload]) end
    fields = [1, 6, 6, 2, 1, ["reserve", 10]]

    invalid = [
      "",
      "[",
      fixture(1) <> "x",
      String.duplicate(" ", 65537) <> fixture(2),
      String.replace(fixture(2), "warehouse.stock", "unknown"),
      String.replace(fixture(2), ",2,[", ",3,["),
      String.replace(fixture(1), "-10,10", "-10,9"),
      String.replace(fixture(1), "debit", "release"),
      wrap.(fields ++ [0]),
      wrap.(tl(fields))
    ]

    bad =
      for {position, value} <- [
            {0, 4},
            {1, 0},
            {2, -1},
            {2, 9_223_372_036_854_775_808},
            {3, 0},
            {4, 3},
            {5, ["reserve", true]},
            {5, ["credit", 1.0]},
            {5, ["debit", 0]},
            {5, ["refund", -1]},
            {5, ["release", 10001]},
            {5, ["unknown", 10]},
            {5, ["credit", 1, 2]}
          ],
          do: wrap.(List.replace_at(fields, position, value))

    run_vm({fixture(2), invalid ++ bad}, """
    {Good,Bad}=Input,
    Snapshot={5,{100,0}},
    lists:foreach(fun(Data) ->
      {error,_}='warehouse.events':decode(Data),
      none='warehouse.audit':recover_encoded(1,Snapshot,[Good,Data],7)
    end,Bad),
    none='warehouse.audit':recover_encoded(4,Snapshot,[],5),
    none='warehouse.audit':recover_encoded(2,Snapshot,[Good],6),
    none='warehouse.audit':recover_encoded(1,Snapshot,[Good,Good],7),
    {some,{90,10}}='warehouse.audit':recover_encoded(1,Snapshot,[Good],6),
    halt(0).
    """)
  end
end
