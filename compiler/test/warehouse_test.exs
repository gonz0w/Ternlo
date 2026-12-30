defmodule Ternlo.WarehouseTest do
  use ExUnit.Case
  @src Path.expand("../../examples/durable", __DIR__)

  test "the worker rejects bad seeds, wrong depot, damaged history and invalid escrow" do
    modules = Ternlo.CLI.compile(@src)

    {log, status} =
      Ternlo.VM.execute(modules, [], """
      M='warehouse.workflow',
      Event = <<"[\\"warehouse.stock\\",1,[1,4,5,2,1,\\"debit\\",-10,10]]">>,
      {some,{80,10}}=M:restore(1,3,90,0,[Event],4),
      none=M:restore(2,3,90,0,[Event],4),
      none=M:restore(1,3,90,0,[Event],5),
      none=M:restore(1,3,90,0,[<<"bad">>],4),
      none=M:restore(1,0,99,0,[],0),
      none=M:restore(1,3,119,2,[],3),
      none=M:restore(1,3,5,0,[Event],4),
      {some,{true,80,<<"credit">>}}=M:plan(<<"debit">>,2,10,90,0),
      {some,{true,80,<<"done">>}}=M:plan(<<"debit">>,0,10,90,0),
      {some,{false,100,<<"refund">>}}=M:plan(<<"credit">>,1,20,100,1),
      {some,{true,100,<<"compensated">>}}=M:plan(<<"refund">>,1,10,90,10),
      none=M:plan(<<"refund">>,1,10,90,9),
      none=M:plan(<<"credit">>,0,1,100,0),
      none=M:plan(<<"done">>,2,1,100,0),
      none=M:plan(<<"debit">>,2,0,100,0),
      halt(0).
      """)

    assert status == 0, log
  end
end
