defmodule Ternlo.RpcTest do
  use ExUnit.Case, async: true

  defp contract(message, params, reply) do
    schema = %{
      "module" => "weather.station",
      "types" => [
        %{"name" => "Fleet", "children" => [%{"actor" => "Meter", "name" => "local"}]},
        %{
          "name" => "Meter",
          "messages" => [
            %{"mode" => "ask", "name" => message, "params" => params, "reply" => reply}
          ]
        }
      ]
    }

    :ternlo_rpc.contract(schema, "Fleet", "local", message)
  end

  test "bounded frames are tied to the declared interface" do
    c = contract("Record", ~w(String Int Bool), "Int")
    args = ["north", -200, true]
    frame = :ternlo_rpc.encode(c, args)
    assert :ternlo_rpc.decode(c, frame) == args

    for bad <- [
          [1, 2, 3],
          ["a", 1],
          ["a", 1, 1],
          [String.duplicate("a", 1025), 0, true],
          ["a", 2 ** 63, true]
        ] do
      assert_raise MatchError, fn -> :ternlo_rpc.encode(c, bad) end
    end

    other = contract("Reset", ~w(String Int Bool), "Int")
    assert_raise FunctionClauseError, fn -> :ternlo_rpc.decode(other, frame) end
    assert_raise MatchError, fn -> :ternlo_rpc.decode(c, frame <> " ") end
  end

  test "local authority cannot be sent" do
    for name <- ~w(Database Deadline SupervisorGrant File) do
      assert_raise MatchError, fn -> contract("Leak", [name], "Int") end
      assert_raise MatchError, fn -> contract("Leak", [], name) end
    end
  end

  test "typed batches validate every call and bound collection depth" do
    c = contract("Measure", ["List<Int>"], "List<Bool>")
    batch = [[[7, 8]], [[9]]]
    frame = :ternlo_rpc.encode_many(c, batch)
    assert :ternlo_rpc.decode_many(c, frame) == batch
    assert_raise MatchError, fn -> :ternlo_rpc.encode_many(c, [[[7]], [["bad"]]]) end
    assert_raise MatchError, fn -> contract("Bad", ["List<Database>"], "Int") end
    assert_raise MatchError, fn -> contract("Bad", ["List<List<List<List<Int>>>>"], "Int") end

    assert_raise FunctionClauseError, fn ->
      :ternlo_rpc.encode_many(c, List.duplicate([[7]], 17))
    end

    assert_raise FunctionClauseError, fn -> :ternlo_rpc.encode_many(c, []) end
  end
end
