Code.require_file("../ops/hosts/provider_check.exs", __DIR__)
Code.require_file("../ops/hosts/provider_loader.exs", __DIR__)

defmodule Ternlo.ProviderLoaderTest do
  use ExUnit.Case
  alias Ternlo.{ProviderCheck, ProviderLoader, Registry}
  @moduletag :tmp_dir
  @targets [:app, :member, :"std.provider"]

  setup %{tmp_dir: dir} do
    root = Path.join(dir, "workspace")

    member = %{
      "name" => "member",
      "version" => "1.0.0",
      "dependencies" => %{},
      "capabilities" => ["provider_verify"]
    }

    app =
      Map.merge(member, %{
        "name" => "app",
        "dependencies" => %{"member" => "1.0.0"},
        "workspace" => ["member"],
        "allow" => %{"member" => ["provider_verify"]}
      })

    for {path, m, dep, name, call} <- [
          {root, app, "member", "run", "member"},
          {Path.join(root, "packages/member"), member, "std.provider", "verify", "provider"}
        ] do
      File.mkdir_p!(Path.join(path, "src"))
      File.write!(Path.join(path, "ternlo.json"), Registry.encode(m))

      File.write!(Path.join(path, "src/main.ternlo"), """
      module #{m["name"]}
      import #{dep}
      pub fn #{name}(g: VerifyGrant) -> Result<Unit, ProviderError> { #{call}.verify(g) }
      """)
    end

    digest = ProviderCheck.resolve(root)
    File.write!(Path.join(root, "ternlo.approved"), digest <> "\n")
    %{root: root, pins: Map.put(ProviderLoader.identity(), "lock", digest)}
  end

  # The trusted test process supplies its own baseline to each fresh VM.
  defp launch(%{root: root, tmp_dir: dir, pins: baseline}, pins, mode \\ "normal") do
    ebin = Application.app_dir(:ternlo, "ebin")

    env =
      for k <-
            ~w(ERL_COMPILER_OPTIONS ERL_AFLAGS ERL_FLAGS ERL_ZFLAGS ERL_LIBS ERL_PATH ELIXIR_ERL_OPTIONS ERL_CRASH_DUMP),
          do: {k, nil}

    vm = if mode in ["renew", "revoke"], do: "otp_vm.exs", else: "inert_vm.exs"
    script = Path.expand("../ops/hosts/#{vm}", __DIR__)

    {out, 0} =
      System.cmd(
        "elixir",
        [
          "--erl",
          "+S 2:2",
          "-pa",
          ebin,
          script,
          root,
          JSON.encode!(pins),
          mode
        ],
        cd: dir,
        env: [{"TERNLO_APPROVED_LOCK", pins["operator"] || baseline["lock"]} | env],
        stderr_to_stdout: true
      )

    String.trim(out)
  end

  defp otp_pins(c), do: Map.put(ProviderLoader.identity(:otp), "lock", c.pins["lock"])

  test "compiled OTP verification renews once and revoked authority makes no second write", c do
    pins = otp_pins(c)
    assert launch(c, pins, "renew") == "verified"
    assert launch(c, pins, "revoke") == "denied"
    assert Enum.all?(@targets, &(:code.is_loaded(&1) == false))
  end

  test "OTP launch rejects inert or changed pins before loading any provider", c do
    pins = otp_pins(c)
    assert launch(c, c.pins, "renew") == "not_started"

    for k <- ~w(profile broker adapter bootstrap lock worker escript) do
      assert Map.has_key?(pins, k)
      assert launch(c, Map.put(pins, k, "changed"), "renew") == "not_started"
    end

    File.write!(Path.join(c.root, "ternlo.approved"), "invalid")
    assert launch(c, pins, "renew") == "not_started"
  end

  test "only a fresh VM loads both checked calls and the inert adapter", c do
    assert launch(c, c.pins) == inspect({:inert_verified, @targets})
    assert Enum.all?(@targets, &(:code.is_loaded(&1) == false))
    assert launch(c, c.pins, "reuse") == inspect({:single_use, @targets})
  end

  test "toolchain, profile, adapter and launch digest must match before load", c do
    for key <- ~w(profile compiler runtime worker escript bootstrap adapter lock emulator) do
      assert Map.has_key?(c.pins, key)
      assert launch(c, Map.put(c.pins, key, "wrong")) == inspect({:rejected, []})
    end
  end

  test "reject preloaded targets and changed approval or input", c do
    assert launch(c, c.pins, "check_only") == inspect({:ok, []})
    assert launch(c, c.pins, "collision") == inspect({:rejected, [:member]})
    assert launch(c, Map.put(c.pins, "operator", "wrong")) == inspect({:rejected, []})
    File.write!(Path.join(c.root, "ternlo.approved"), "wrong\n")
    assert launch(c, c.pins) == inspect({:rejected, []})
    File.write!(Path.join(c.root, "ternlo.approved"), c.pins["lock"] <> "\n")
    File.write!(Path.join(c.root, "src/main.ternlo"), " ", [:append])
    assert launch(c, c.pins) == inspect({:rejected, []})
    revised = ProviderCheck.resolve(c.root)
    File.write!(Path.join(c.root, "ternlo.approved"), revised <> "\n")
    assert launch(c, Map.put(c.pins, "operator", revised)) == inspect({:rejected, []})
  end

  test "a pending member rejects the atomic load after validation without starting execution",
       c do
    assert launch(c, c.pins, "pending") ==
             inspect({{:rejected, :atomic_attempted, :no_execution}, []})
  end

  test "independent watchdog bounds a stalled owner" do
    {pid, ref} = spawn_monitor(fn -> Process.sleep(:infinity) end)
    assert ProviderLoader.watch(pid, ref, 10) == :rejected
    refute Process.alive?(pid)
  end

  test "artifact validation rejects missing metadata and a substituted call edge", c do
    assert ProviderLoader.validate([%{}, %{}], [%{}, %{}], c.pins) == :rejected

    forms = [
      {:attribute, 1, :module, :app},
      {:attribute, 1, :export, [run: 1]},
      {:function, 1, :run, 1,
       [
         {:clause, 1, [{:var, 1, :G}], [],
          [
            {:call, 1, {:remote, 1, {:atom, 1, :other}, {:atom, 1, :verify}}, [{:var, 1, :G}]}
          ]}
       ]}
    ]

    {:ok, :app, beam} = :compile.noenv_forms(forms, [:binary, :deterministic])

    export = %{
      name: "run",
      pure: false,
      optional: [],
      sendable: [],
      parameters: [%{name: "g", type: "VerifyGrant"}],
      returns: "Result<Unit, ProviderError>"
    }

    manifest = %{
      module: "app",
      format: 1,
      exports: [export],
      types: [],
      tests: [],
      source_sha256: Registry.hash("fixture"),
      beam_sha256: Registry.hash(beam)
    }

    artifact = %{name: "app", manifest: manifest, beam: beam}

    entry = %{source: "fixture"}
    refute ProviderLoader.compiled?(entry, artifact, :app, :run, :member)
    assert ProviderLoader.compiled?(entry, artifact, :app, :run, :other)
    refute ProviderLoader.compiled?(%{source: "changed"}, artifact, :app, :run, :other)
    refute ProviderLoader.compiled?(entry, %{artifact | beam: <<>>}, :app, :run, :other)
  end

  test "late, malformed, repeated or unconfirmed evidence cannot succeed" do
    evidence = %{outcome: {:ok, :unit}, observed: {:ok, :unit}, calls: 1, receipt: :observed}
    assert ProviderLoader.accept(evidence, 9, 10) == :confirmed

    for change <- [%{outcome: :ok}, %{observed: :lost}, %{calls: 2}, %{receipt: :unknown}] do
      refute ProviderLoader.accept(Map.merge(evidence, change), 9, 10) == :confirmed
    end

    for t <- [10, 11], do: refute(ProviderLoader.accept(evidence, t, 10) == :confirmed)
    assert ProviderLoader.finish(:confirmed, [:setup, :verification, :stopped]) == :inert_verified

    for events <- [
          [:setup, :stopped],
          [:setup, :setup, :stopped],
          [:setup, :verification],
          [:setup, :verification, :lost, :stopped]
        ] do
      assert ProviderLoader.finish(:confirmed, events) == :rejected
    end
  end
end
