defmodule Ternlo.ServiceTest do
  use ExUnit.Case
  @moduletag :tmp_dir
  @root Path.expand("../../examples/service", __DIR__)

  test "repository and remote calls are fallible, deadline-bound, effectful and local" do
    for t <- ~w(ReadingRepo RemoteReadings) do
      args = "(r: #{t}, d: Deadline)"

      assert {:ok, _} =
               Ternlo.check(
                 "module demo\nfn read#{args} -> Option<Int> ! ServiceError { r.get_reading(42,d)? }"
               )

      for bad <- [
            "pure fn f#{args} -> Option<Int> ! ServiceError { r.get_reading(42,d)? }",
            "fn f#{args} -> Unit { let ignored = r.get_reading(42,d)\n() }",
            "fn f#{args} -> Option<Int> ! ServiceError { r.get_reading(42,3)? }",
            "fn f#{args} -> Int ! ServiceError { r.put_reading(42,true,d)? }",
            "fn f#{args} -> Int ! CallError { r.put_reading(42,100,d)? }",
            "fn f#{args} -> Int ! ServiceError { r.put_reading(42,100)? }",
            "type #{t} { id: Int }"
          ] do
        assert {:error, _} = Ternlo.check("module demo\n" <> bad), bad
      end

      assert {:error, [%{code: "E5005"}]} =
               Ternlo.check(
                 "module demo\nfn check<T: Sendable>(x:T) -> T { x }\nfn f#{args} { check(Some(r)) }"
               )
    end
  end

  test "offline SQL contract refuses drift", %{tmp_dir: tmp} do
    File.cp_r!(Path.join(@root, "sql"), tmp)
    assert map_size(Ternlo.ServiceRelease.sql(tmp)) == 6
    File.write!(Path.join(tmp, "get.sql"), "SELECT 1")
    assert_raise Mix.Error, ~r/S7001/, fn -> Ternlo.ServiceRelease.sql(tmp) end
  end

  test "standalone release rebuild checks inventory and content", %{tmp_dir: tmp} do
    out = Path.join(tmp, "service")
    id = Ternlo.ServiceRelease.build(@root, out)
    assert File.regular?(Path.join(out, "ebin/ternlo_pg.beam"))
    assert id == Ternlo.ServiceRelease.verify(@root, out)
    File.write!(Path.join(out, "sql/insert.sql"), "bad")
    assert_raise Mix.Error, ~r/S7003/, fn -> Ternlo.ServiceRelease.verify(@root, out) end
    File.write!(Path.join(out, "unexpected"), "bad")
    assert_raise Mix.Error, ~r/S7003/, fn -> Ternlo.ServiceRelease.verify(@root, out) end
  end
end
