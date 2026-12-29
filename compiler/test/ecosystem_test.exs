defmodule Ternlo.EcosystemTest do
  use ExUnit.Case, async: true
  alias Ternlo.{Ecosystem, Registry, PackageCLI, Workspace}
  @app Path.expand("../../examples/rest-packages", __DIR__)
  @moduletag :tmp_dir

  defp copy(dir) do
    dest = Path.join(dir, "workspace")
    File.cp_r!(@app, dest)
    dest
  end

  defp update(path, f) do
    File.write!(path, File.read!(path) |> JSON.decode!() |> f.() |> Registry.encode())
  end

  test "aggregate authority stays at the root even with an explicit member allowance", %{
    tmp_dir: dir
  } do
    root = copy(dir)

    update(
      Path.join(root, "ternlo.json"),
      &put_in(&1, ["allow", "sensor_client"], ["http", "grants"])
    )

    update(
      Path.join(root, "packages/sensor_client/ternlo.json"),
      &Map.put(&1, "capabilities", ["http", "grants"])
    )

    assert_raise Mix.Error, ~r/only the root may hold aggregate Grants/, fn ->
      Ecosystem.resolve(root)
    end
  end

  test "stable SemVer including zero-major and explicit pre-release boundaries" do
    assert Ecosystem.matches?("1.9.9", "^1.0.0")
    refute Ecosystem.matches?("2.0.0", "^1.0.0")
    refute Ecosystem.matches?("0.4.0", "^0.3.0")
    refute Ecosystem.matches?("0.0.4", "^0.0.3")
    refute Ecosystem.matches?("1.2.1-rc.1", "^1.2.0")
    assert Ecosystem.matches?("1.2.1-rc.1", "1.2.1-rc.1")
    assert_raise Mix.Error, fn -> Ecosystem.requirement("nightly") end
  end

  test "workspace verification is location independent and documents the transitive edge", %{
    tmp_dir: dir
  } do
    p = Ecosystem.verify(copy(dir))
    assert p.lock == Ecosystem.verify(@app).lock
    assert p.lock == Ecosystem.resolve(Path.join(dir, "workspace")).lock
    bom = PackageCLI.sbom(p)
    assert length(bom["components"]) == 3

    assert Enum.any?(
             bom["dependencies"],
             &(&1["ref"] == "pkg:generic/ternlo/sensor_client@2.0.0" and
                 &1["dependsOn"] == ["pkg:generic/ternlo/sensor_validation@1.2.0"])
           )

    assert Enum.sort(Ternlo.Stdlib.modules()) ==
             Enum.sort(Map.keys(Ternlo.Stdlib.operations(%{})))

    member = Path.join(@app, "packages/sensor_client/src/client.ternlo")
    assert Workspace.root(member, @app) == @app
    assert {:ok, i} = Workspace.analyze(@app)
    assert i.defs["web.client.latest"].path == member
  end

  test "content drift requires an explicit new review", %{tmp_dir: dir} do
    root = copy(dir)
    File.write!(Path.join(root, "packages/sensor_client/src/client.ternlo"), "\n", [:append])
    assert_raise Mix.Error, ~r/lock mismatch/, fn -> Ternlo.CLI.check(root) end
    p = Ecosystem.resolve(root)
    assert_raise Mix.Error, ~r/approve lock/, fn -> Ternlo.CLI.check(root) end

    assert_raise Mix.Error, ~r/approval digest/, fn ->
      Ecosystem.approve(root, String.duplicate("0", 64))
    end

    Ecosystem.approve(root, p.digest)
    assert length(Ternlo.CLI.check(root)) == 8
  end

  test "missing declaration and missing policy approval are separate errors", %{tmp_dir: dir} do
    root = copy(dir)
    update(Path.join(root, "ternlo.json"), &Map.delete(&1, "allow"))
    assert_raise Mix.Error, ~r/capability policy/, fn -> Ecosystem.resolve(root) end
    File.cp!(Path.join(@app, "ternlo.json"), Path.join(root, "ternlo.json"))

    update(
      Path.join(root, "packages/sensor_client/ternlo.json"),
      &Map.put(&1, "capabilities", [])
    )

    assert_raise Mix.Error, ~r/undeclared capabilities.*http/, fn -> Ecosystem.resolve(root) end
  end

  test "workspace edges, version conflicts, cycles, links and undeclared fields", %{tmp_dir: dir} do
    root = copy(dir)
    config = Path.join(root, "packages/sensor_client/ternlo.json")
    original = File.read!(config)

    for {deps, reason} <- [
          {%{}, ~r/imports/},
          {%{"sensor_validation" => "^2.0.0"}, ~r/compatible/},
          {%{"sensor_client" => "2.0.0"}, ~r/cycle/}
        ] do
      update(config, &Map.put(&1, "dependencies", deps))
      assert_raise Mix.Error, reason, fn -> Ecosystem.resolve(root) end
    end

    update(config, &Map.put(&1, "install", "disabled"))
    assert_raise Mix.Error, ~r/manifest fields/, fn -> Ecosystem.resolve(root) end
    File.write!(config, original)
    File.ln_s!("client.ternlo", Path.join(root, "packages/sensor_client/src/link.ternlo"))
    assert_raise Mix.Error, ~r/linked/, fn -> Ecosystem.resolve(root) end
  end

  test "local registry backtracks when a later edge narrows a shared version", %{tmp_dir: dir} do
    dir = Path.join(dir, "consumer")
    File.mkdir_p!(Path.join(dir, "src"))
    pin = Registry.keygen(Path.join(dir, "private"))
    key = Path.join(dir, "private/signing.key")
    registry = Path.join(dir, "registry")
    base = %{"name" => "app", "version" => "1.0.0", "dependencies" => %{}, "capabilities" => []}

    for {n, v, deps, imports} <- [
          {"alpha", "1.0.0", %{}, ""},
          {"alpha", "1.1.0", %{}, ""},
          {"beta", "1.0.0", %{"alpha" => "1.0.0"}, "import alpha\n"}
        ] do
      m = %{base | "name" => n, "version" => v, "dependencies" => deps}

      body = %{
        "manifest" => m,
        "files" => %{
          "main.ternlo" => "module #{n}\n#{imports}pub pure fn value() -> Int { 42 }\n"
        }
      }

      Registry.publish(body, registry, key)
    end

    root =
      Map.merge(base, %{
        "registry" => "registry",
        "publishers" => %{"alpha" => pin, "beta" => pin},
        "dependencies" => %{"alpha" => "^1.0.0", "beta" => "1.0.0"}
      })

    File.write!(Path.join(dir, "ternlo.json"), Registry.encode(root))

    File.write!(
      Path.join(dir, "src/app.ternlo"),
      "module app\nimport alpha\nimport beta\npub pure fn answer() -> Int { alpha.value() + beta.value() }\n"
    )

    plan = Ecosystem.resolve(dir)
    assert plan.all["alpha"].m["version"] == "1.0.0"
    Ecosystem.approve(dir, plan.digest)
    assert Ecosystem.verify(dir).lock == plan.lock
    file = Path.join(registry, "alpha/1.0.0.json")
    blob = File.read!(file)
    body = Registry.decode(blob)["body"]
    changed = put_in(body, ["files", "main.ternlo"], "module alpha\n")
    assert_raise Mix.Error, ~r/immutable/, fn -> Registry.publish(changed, registry, key) end

    assert_raise Mix.Error, ~r/signature/, fn ->
      Registry.verify(String.replace(blob, "42", "43"), "alpha", "1.0.0", pin)
    end

    assert_raise Mix.Error, ~r/publisher/, fn ->
      Registry.verify(blob, "alpha", "1.0.0", Registry.keygen(Path.join(dir, "other")))
    end

    File.write!(Path.join([dir, ".ternlo", plan.all["alpha"].sha <> ".json"]), blob <> " ")
    assert_raise Mix.Error, ~r/digest mismatch/, fn -> Ecosystem.verify(dir) end
    assert Ecosystem.verify(dir, :fetch).lock == plan.lock
  end

  test "advisory feed matches resolved versions", %{tmp_dir: dir} do
    file = Path.join(dir, "advisories.json")

    ExUnit.CaptureIO.capture_io(fn ->
      File.write!(
        file,
        Registry.encode([
          %{"package" => "sensor_client", "affected" => "< 2.0.0", "id" => "TEST-1"}
        ])
      )

      PackageCLI.run(["audit", @app, file])
      update(file, fn [item] -> [Map.put(item, "affected", "^2.0.0")] end)
      assert_raise Mix.Error, ~r/TEST-1/, fn -> PackageCLI.run(["audit", @app, file]) end
    end)
  end

  test "migration changes invalidate a previously approved web lock", %{tmp_dir: dir} do
    root = copy(dir)
    File.write!(Path.join(root, "sql/migrations/002_events.sql"), "\n", [:append])
    assert_raise Mix.Error, ~r/lock mismatch/, fn -> Ecosystem.verify(root) end
  end

  test "package test runs the client with its own dependency closure" do
    log = ExUnit.CaptureIO.capture_io(fn -> PackageCLI.run(["test", @app, "sensor_client"]) end)
    assert log =~ "pass sensors.client_tests.verify_sensor_identity"
    refute log =~ "web.tests"
    refute log =~ "validation_tests"
  end

  test "a release build includes the approved inventory and matching SBOM" do
    plan = Ecosystem.verify(@app)
    artifacts = Ternlo.Artifacts.files(@app)
    assert artifacts["packages.lock"] == plan.lock
    assert artifacts["ternlo.cdx.json"] == Registry.encode(PackageCLI.sbom(plan))

    for name <- ~w(web.app web.client web.middleware web.validation),
        do: assert(Map.has_key?(artifacts, name <> ".beam"))
  end
end
