defmodule Ternlo.ClusterTest do
  use ExUnit.Case, async: true
  alias Ternlo.{Project, Ecosystem, Artifacts}

  test "fallible remote classification is typed and effectful" do
    for {body, code} <- [
          {"pure fn f(r: Database,d: Deadline) { cluster.classify(r,1,2,d) }", "E2001"},
          {"fn f(r: Database,d: Deadline) { cluster.classify(r,1,true,d) }", "E1001"},
          {"fn f(r: Database,d: Deadline) { cluster.classify(r,1,2) }", "E1003"},
          {"fn f(r: Database,d: Deadline) { let x = cluster.classify(r,1,2,d)\n () }", "E3001"}
        ] do
      assert {:error, "file", [%{code: ^code}]} =
               Project.check(%{"file" => "module sample\nimport std.cluster\n" <> body})
    end
  end

  test "only keys on the removed member move and order is irrelevant" do
    owners =
      for i <- 1..4096 do
        id = :ternlo_mesh.owner(1, i, [1, 2, 3])
        assert id == :ternlo_mesh.owner(1, i, [3, 1, 2])
        if id != 2, do: assert(id == :ternlo_mesh.owner(1, i, [1, 3]))
        id
      end

    for {_id, n} <- Enum.frequencies(owners), do: assert(n in 1100..1650)
    assert [2, 3, 1] == Enum.map([7, 8, 9], &:ternlo_mesh.owner(1, &1, [1, 2, 3]))
  end

  test "v1 rejects unknown versions, out-of-scope identifiers, bad lengths and deadlines" do
    frame = fn version, tenant, sensor, ttl ->
      <<version, 1, 2, 17::64, tenant::64, sensor::32, 42::32, -1::16-signed, ttl::16,
        String.duplicate("a", 32)::binary, String.duplicate("b", 16)::binary>>
    end

    valid = frame.(1, 1, 7, 100)
    assert {2, 17, 7, 42, -1, 100, _, _} = :ternlo_mesh.decode(valid)

    for bad <- [
          frame.(2, 1, 7, 100),
          frame.(1, 2, 7, 100),
          frame.(1, 1, 10, 100),
          frame.(1, 1, 8, 0),
          frame.(1, 1, 9, 3001),
          valid <> "!",
          binary_part(valid, 0, 30)
        ] do
      assert :invalid == :ternlo_mesh.decode(bad)
    end
  end

  test "database reads, transactions and out-of-scope writes have no remote authority" do
    for grant <- [
          {:db, nil, nil, [1, 7], false, 1},
          {:tx, nil, nil, [1, 7], true, 1},
          {:db, nil, nil, [2, 7], true, 1},
          {:db, nil, nil, [1, 10], true, 1}
        ] do
      assert {:error, :Denied} = :ternlo_mesh.classify(grant, 1, 100, {:deadline, 1})
    end
  end

  @tag :tmp_dir
  test "approved source overlay links a supervised classifier and requires the capability", %{
    tmp_dir: dir
  } do
    base = Path.expand("../../examples/rest-packages", __DIR__)
    recipe = Path.expand("../../examples/cluster", __DIR__)

    for part <- ~w(sql packages web.json),
        do: File.cp_r!(Path.join(base, part), Path.join(dir, part))

    for part <- ~w(src ternlo.json ternlo.approved ternlo.lock),
        do: File.cp_r!(Path.join(recipe, part), Path.join(dir, part))

    File.cp!(Path.join(base, "src/tests.ternlo"), Path.join(dir, "src/tests.ternlo"))
    files = Artifacts.files(dir)
    assert files["ternlo_mesh.beam"] && files["web.shard.beam"]
    metadata = JSON.decode!(files["web.shard.ternlo.json"])

    assert [
             %{
               "messages" => [
                 %{
                   "mode" => "ask",
                   "name" => "Classify",
                   "params" => ["Int", "Int", "Int"],
                   "reply" => "Bool"
                 }
               ]
             }
             | _
           ] = metadata["types"]

    path = Path.join(dir, "ternlo.json")

    File.write!(
      path,
      File.read!(path)
      |> JSON.decode!()
      |> Map.update!("capabilities", &List.delete(&1, "cluster"))
      |> JSON.encode!()
    )

    assert_raise Mix.Error, ~r/undeclared capabilities.*cluster/, fn -> Ecosystem.resolve(dir) end
  end
end
