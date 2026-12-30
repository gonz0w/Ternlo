Code.require_file("../ops/hosts/provider_check.exs", __DIR__)
Code.require_file("../ops/hosts/provider_loader.exs", __DIR__)

defmodule Ternlo.CheckedHandoffTest do
  use ExUnit.Case
  alias Ternlo.{ProviderCheck, ProviderLoader, Registry}
  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    root = Path.join(dir, "workspace")
    caps = ["provider_issue", "provider_verify"]

    member = %{
      "name" => "member",
      "version" => "1.0.0",
      "dependencies" => %{},
      "capabilities" => caps
    }

    app =
      Map.merge(member, %{
        "name" => "app",
        "workspace" => ["member"],
        "dependencies" => %{"member" => "1.0.0"},
        "allow" => %{"member" => caps}
      })

    for {path, m, dep, call} <- [
          {root, app, "member", "member"},
          {Path.join(root, "packages/member"), member, "std.provider", "provider"}
        ] do
      File.mkdir_p!(Path.join(path, "src"))
      File.write!(Path.join(path, "ternlo.json"), Registry.encode(m))

      File.write!(Path.join(path, "src/main.ternlo"), """
      module #{m["name"]}
      import #{dep}
      pub fn issue(g: IssueGrant) -> Result<Unit, ProviderError> { #{call}.issue(g) }
      pub fn verify(g: VerifyGrant) -> Result<Unit, ProviderError> { #{call}.verify(g) }
      """)
    end

    digest = ProviderCheck.resolve_handoff(root)
    File.write!(Path.join(root, "ternlo.approved"), digest <> "\n")
    %{root: root, pins: Map.put(ProviderLoader.identity(:handoff), "lock", digest)}
  end

  defp launch(c, mode, pins) do
    env =
      for k <-
            ~w(ERL_COMPILER_OPTIONS ERL_AFLAGS ERL_FLAGS ERL_ZFLAGS ERL_LIBS ERL_PATH ELIXIR_ERL_OPTIONS ERL_CRASH_DUMP),
          do: {k, nil}

    script = Path.expand("../ops/hosts/#{Map.get(c, :vm, "handoff_vm.exs")}", __DIR__)

    {out, 0} =
      System.cmd(
        "elixir",
        [
          "--erl",
          "+S 2:2",
          "-pa",
          Application.app_dir(:ternlo, "ebin"),
          script,
          c.root,
          JSON.encode!(pins),
          mode
        ],
        cd: c.tmp_dir,
        env: [{"TERNLO_APPROVED_LOCK", c.pins["lock"]} | env],
        stderr_to_stdout: true
      )

    String.trim(out)
  end

  defp live(c) do
    pins = Map.put(ProviderLoader.identity(:live_handoff), "lock", c.pins["lock"])
    Map.merge(c, %{vm: "live_handoff_vm.exs", pins: pins})
  end

  test "live OTP issuance drains and the issuer exits before checked verification", c do
    c = live(c)
    assert launch(c, "valid", c.pins) == "live_verified"

    for mode <- ~w(missing unrelated transferred wrong_action revoked revoked_after) do
      assert launch(c, mode, c.pins) == "live_denied"
    end
  end

  test "live handoff rejects model pins and mismatched host or provider before startup", c do
    live = live(c)
    assert launch(live, "valid", c.pins) == "not_started"

    for key <- ~w(adapter bootstrap broker lock) do
      assert Map.has_key?(live.pins, key)
      assert launch(live, "valid", Map.put(live.pins, key, "changed")) == "not_started"
    end
  end

  test "compiled issue, observed issuer exit and independent compiled verify", c do
    assert launch(c, "valid", c.pins) == "model_verified"

    for mode <- ~w(missing unrelated transferred wrong_action revoked) do
      assert launch(c, mode, c.pins) == "model_denied"
    end
  end

  test "admission rejects a substituted profile, pin or permission before host startup", c do
    assert launch(c, "valid", ProviderLoader.identity(:otp) |> Map.put("lock", c.pins["lock"])) ==
             "not_started"

    for key <- ~w(adapter bootstrap model lock) do
      assert Map.has_key?(c.pins, key)
      assert launch(c, "valid", Map.put(c.pins, key, "changed")) == "not_started"
    end

    path = Path.join(c.root, "ternlo.json")
    m = path |> File.read!() |> Registry.decode()
    File.write!(path, Registry.encode(put_in(m, ["allow", "member"], ["provider_verify"])))
    assert launch(c, "valid", c.pins) == "not_started"
  end

  test "handoff sources cannot switch actions or use ordinary approval", c do
    assert_raise Mix.Error, ~r/workspace policy/, fn -> ProviderCheck.resolve(c.root) end

    for dir <- [c.root, Path.join(c.root, "packages/member")] do
      path = Path.join(dir, "src/main.ternlo")
      original = File.read!(path)

      for changed <- [
            String.replace(original, ".issue(g)", ".verify(g)"),
            String.replace(original, "IssueGrant", "VerifyGrant")
          ] do
        File.write!(path, changed)

        assert_raise Mix.Error, ~r/handoff declaration/, fn ->
          ProviderCheck.resolve_handoff(c.root)
        end
      end

      File.write!(path, original)
    end
  end

  test "each compiled function must forward to its own action even with matching imports" do
    assert forwarded?(:issue, :verify)
    refute forwarded?(:verify, :issue)
  end

  defp forwarded?(issue, verify) do
    calls = [issue: issue, verify: verify]

    functions =
      for {name, target} <- calls do
        arg = {:var, 1, :G}
        remote = {:remote, 1, {:atom, 1, :member}, {:atom, 1, target}}
        {:function, 1, name, 1, [{:clause, 1, [arg], [], [{:call, 1, remote, [arg]}]}]}
      end

    forms = [
      {:attribute, 1, :module, :app},
      {:attribute, 1, :export, [issue: 1, verify: 1]} | functions
    ]

    {:ok, :app, beam} = :compile.noenv_forms(forms, [:binary, :deterministic])

    exports =
      for {name, type} <- [{"issue", "IssueGrant"}, {"verify", "VerifyGrant"}] do
        %{
          name: name,
          pure: false,
          optional: [],
          sendable: [],
          parameters: [%{name: "g", type: type}],
          returns: "Result<Unit, ProviderError>"
        }
      end

    manifest = %{
      module: "app",
      format: 1,
      exports: exports,
      types: [],
      tests: [],
      source_sha256: Registry.hash("fixture"),
      beam_sha256: Registry.hash(beam)
    }

    ProviderLoader.compiled?(
      %{source: "fixture"},
      %{name: "app", manifest: manifest, beam: beam},
      :app,
      [:issue, :verify],
      :member
    )
  end
end
