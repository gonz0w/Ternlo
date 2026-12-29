defmodule Ternlo.DurableTest do
  use ExUnit.Case
  @audit Path.expand("../measurements/m18/recovery.json", __DIR__)
  @app Path.expand("../../examples/durable", __DIR__)

  test "replay the PostgreSQL history from zero and from the latest snapshot on a clean VM" do
    report = File.read!(@audit) |> JSON.decode!()
    audit = report["audit"]

    inputs =
      for s <- audit["snapshots"] do
        depot = s["depot"]

        events =
          for e <- audit["events"],
              e["depot"] == depot,
              do: {e["seq"], {e["delta"], e["hold_delta"]}}

        {Enum.at([57, 99, 105], depot - 1), {s["seq"], {s["available"], s["held"]}}, events}
      end

    modules = Ternlo.CLI.compile(Path.join(@app, "audit"))

    {log, status} =
      Ternlo.VM.execute(modules, inputs, """
      lists:foreach(fun({Stock,{N,_}=Snapshot,Events}) ->
        Last=length(Events),
        Zero={0,{100,0}},
        {some,{Stock,0}}='warehouse.audit':recover(Zero,Events,Last),
        {some,{Stock,0}}='warehouse.audit':recover(Snapshot,lists:nthtail(N,Events),Last),
        none='warehouse.audit':recover(Zero,tl(Events),Last),
        none='warehouse.audit':recover(Zero,[hd(Events)|Events],Last),
        none='warehouse.audit':recover(Zero,Events,Last+1)
      end,Input),halt(0).
      """)

    assert status == 0, log
  end

  test "fault records have one receipt per command and no residual holds" do
    report = File.read!(@audit) |> JSON.decode!()
    audit = report["audit"]
    assert Enum.map(audit["receipts"], & &1["key"]) == Enum.to_list(1..12)
    assert audit["pending"] == 0
    assert Enum.all?(report["final"], &(&1["held"] == 0))
    phases = Enum.group_by(audit["events"], & &1["key"], & &1["phase"])
    assert phases[5] == ["debit"]
    assert Enum.sort(phases[11]) == ["credit", "debit", "release"]
    assert Enum.sort(phases[12]) == ["debit", "refund"]
  end

  test "manifest codecs handle bounded nested composites and reject wrong arity, shape or type" do
    path = Path.expand("../ops/hosts/ternlo_peer.erl", __DIR__) |> String.to_charlist()
    {:ok, :ternlo_peer, beam} = :compile.file(path, [:binary, :export_all])

    {log, status} =
      Ternlo.VM.execute([], beam, """
      {module,ternlo_peer}=code:load_binary(ternlo_peer,"codec-test",Input),
      Type=ternlo_peer:codec(<<"(Bool, List<(Int, String)>)">>),
      V={true,[{3,<<"a">>}]},
      Wire=ternlo_peer:convert(out,Type,V),
      V=ternlo_peer:convert(in,Type,json:decode(iolist_to_binary(json:encode(Wire)))),
      lists:foreach(fun(Bad)->
          case catch ternlo_peer:convert(in,Type,Bad) of {'EXIT',_}->ok;_->error(accepted) end
      end,[[true],[true,[[false,<<"a">>]]],[true,lists:duplicate(129,[3,<<"a">>])],false]),
      halt(0).
      """)

    assert status == 0, log
  end
end
