Code.require_file("../ops/hosts/provider_check.exs", __DIR__)
Code.require_file("../ops/hosts/provider_loader.exs", __DIR__)

defmodule Ternlo.CheckedHandoffTest do
  use ExUnit.Case
  alias Ternlo.{ProviderCheck, ProviderLoader, Registry}
  @moduletag :tmp_dir

  setup %{tmp_dir: dir} = context do
    store = context[:store]
    root = Path.join(dir, "workspace")
    caps = ["provider_issue", "provider_verify"]

    caps = if store, do: caps ++ ["provider_rotate", "provider_logout"], else: caps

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

      extra =
        if store do
          """
          pub fn rotate(g: RotateGrant) -> Result<Unit, ProviderError> { #{call}.rotate(g) }
          pub fn logout(g: LogoutGrant) -> Result<Unit, ProviderError> { #{call}.logout(g) }
          """
        else
          ""
        end

      File.write!(
        Path.join(path, "src/main.ternlo"),
        """
        module #{m["name"]}
        import #{dep}
        pub fn issue(g: IssueGrant) -> Result<Unit, ProviderError> { #{call}.issue(g) }
        pub fn verify(g: VerifyGrant) -> Result<Unit, ProviderError> { #{call}.verify(g) }
        """ <> extra
      )
    end

    profile = if store, do: {:lifecycle, store}, else: :handoff

    digest =
      if store,
        do: ProviderCheck.resolve_lifecycle(root),
        else: ProviderCheck.resolve_handoff(root)

    File.write!(Path.join(root, "ternlo.approved"), digest <> "\n")
    %{root: root, pins: Map.put(ProviderLoader.identity(profile), "lock", digest)}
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

  for store <- [:immutable, :process] do
    @tag store: store
    test "checked issue, rotate, deny old, verify replacement, logout and deny reuse on #{store}",
         c do
      assert launch(Map.put(c, :vm, "lifecycle_vm.exs"), Atom.to_string(c.store), c.pins) ==
               "model_lifecycle_verified"
    end
  end

  @tag store: :immutable
  test "lifecycle admission binds store, profile, lock, host, model and adapter", c do
    c = Map.put(c, :vm, "lifecycle_vm.exs")
    assert launch(c, "process", c.pins) == "not_started"

    assert launch(
             c,
             "immutable",
             Map.put(ProviderLoader.identity(:handoff), "lock", c.pins["lock"])
           ) == "not_started"

    for key <- ~w(lock bootstrap model adapter) do
      assert launch(c, "immutable", Map.replace!(c.pins, key, "changed")) == "not_started"
    end

    assert_raise Mix.Error, ~r/workspace policy/, fn -> ProviderCheck.resolve_handoff(c.root) end
  end

  @tag store: :process
  test "lifecycle resolution checks permissions and grants independently of lock validation", c do
    for dir <- [c.root, Path.join(c.root, "packages/member")] do
      manifest = Path.join(dir, "ternlo.json")
      original = File.read!(manifest)
      key = if dir == c.root, do: ["allow", "member"], else: ["capabilities"]
      reduced = update_in(Registry.decode(original), key, &List.delete(&1, "provider_logout"))
      File.write!(manifest, Registry.encode(reduced))

      assert_raise Mix.Error, ~r/workspace policy/, fn ->
        ProviderCheck.resolve_lifecycle(c.root)
      end

      File.write!(manifest, original)

      path = Path.join(dir, "src/main.ternlo")
      source = File.read!(path)

      for changed <- [
            String.replace(source, "RotateGrant", "LogoutGrant"),
            String.replace(source, ".logout(g)", ".rotate(g)")
          ] do
        File.write!(path, changed)

        assert_raise Mix.Error, ~r/handoff declaration/, fn ->
          ProviderCheck.resolve_lifecycle(c.root)
        end
      end

      File.write!(path, source)
    end

    assert ProviderCheck.resolve_lifecycle(c.root) == c.pins["lock"]
  end

  for backend <- [:immutable, :process] do
    @tag store: backend, live_store: true
    test "live checked lifecycle and loss boundaries on #{backend}", c do
      live = Map.put(c, :vm, "live_lifecycle_vm.exs")
      pins = Map.put(ProviderLoader.identity({:live_lifecycle, c.store}), "lock", c.pins["lock"])
      mode = Atom.to_string(c.store)
      assert launch(live, mode, pins) == "live_lifecycle_verified"
      assert launch(live, mode <> "-provider_loss", pins) == "committed_undelivered"

      if c.store == :process do
        assert launch(live, "process-store_loss", pins) == "unknown"
      end

      assert launch(live, mode, c.pins) == "not_started"
      assert launch(live, mode, Map.replace!(pins, "broker", "changed")) == "not_started"
    end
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
    assert forwarded?(issue: :issue, verify: :verify)
    refute forwarded?(issue: :verify, verify: :issue)
    assert forwarded?(issue: :issue, verify: :verify, rotate: :rotate, logout: :logout)
    refute forwarded?(issue: :issue, verify: :verify, rotate: :logout, logout: :rotate)
  end

  defp forwarded?(calls) do
    functions =
      for {name, target} <- calls do
        arg = {:var, 1, :G}
        remote = {:remote, 1, {:atom, 1, :member}, {:atom, 1, target}}
        {:function, 1, name, 1, [{:clause, 1, [arg], [], [{:call, 1, remote, [arg]}]}]}
      end

    forms = [
      {:attribute, 1, :module, :app},
      {:attribute, 1, :export, Enum.map(calls, fn {name, _} -> {name, 1} end)} | functions
    ]

    {:ok, :app, beam} = :compile.noenv_forms(forms, [:binary, :deterministic])

    exports =
      for {action, _} <- calls do
        name = Atom.to_string(action)
        type = String.capitalize(name) <> "Grant"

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
      Keyword.keys(calls),
      :member
    )
  end
end
