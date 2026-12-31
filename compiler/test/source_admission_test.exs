Code.require_file("../ops/hosts/source_admission.exs", __DIR__)

defmodule Ternlo.SourceAdmissionTest do
  use ExUnit.Case
  alias Ternlo.{SourceAdmission, Registry, Ecosystem, Project}
  @moduletag :tmp_dir
  @profile :verify_v1
  @caps ["provider_verify"]
  @member %{
    "name" => "sessions",
    "version" => "1.0.0",
    "dependencies" => %{},
    "capabilities" => @caps
  }
  @app Map.merge(@member, %{
         "name" => "app",
         "dependencies" => %{"sessions" => "1.0.0"},
         "workspace" => ["sessions"],
         "allow" => %{"sessions" => @caps}
       })
  @root_source """
  module app
  import sessions
  pub fn run(g: VerifyGrant) -> Result<Unit, ProviderError> { sessions.verify(g) }
  """
  @member_source """
  module sessions
  import std.provider
  pub fn verify(g: VerifyGrant) -> Result<Unit, ProviderError> { provider.verify(g) }
  """
  @declaration """
  module spec
  pub opaque type VerifyGrant { Hidden }
  pub type ProviderError { Rejected, Unavailable, UnknownOutcome }
  pub fn verify(g: VerifyGrant) -> Result<Unit, ProviderError> { () }
  """
  @pins %{profile: @profile, declaration: Registry.hash(@declaration)}

  setup %{tmp_dir: dir} do
    old = System.get_env("TERNLO_APPROVED_LOCK")

    on_exit(fn ->
      if old,
        do: System.put_env("TERNLO_APPROVED_LOCK", old),
        else: System.delete_env("TERNLO_APPROVED_LOCK")
    end)

    root = Path.join(dir, "fixture")
    member = Path.join(root, "packages/sessions")

    for {path, m, source} <- [{root, @app, @root_source}, {member, @member, @member_source}] do
      File.mkdir_p!(Path.join(path, "src"))
      File.write!(Path.join(path, "ternlo.json"), Registry.encode(m))
      File.write!(Path.join(path, "src/main.ternlo"), source)
    end

    bytes = lock(@root_source, @member_source)
    approve(root, bytes)
    %{root: root, member: member, lock: bytes}
  end

  # Construct the operator's expected inputs independently of the candidate checker.
  defp lock(app, member) do
    packages =
      for {m, src, origin, dep} <- [
            {@app, app, "root", "sessions"},
            {@member, member, "workspace", "std.provider"}
          ],
          into: %{} do
        body = %{"manifest" => m, "files" => %{"main.ternlo" => src}}

        {m["name"],
         %{
           m: m,
           sha: Registry.hash(Registry.encode(body)),
           origin: origin,
           modules: [m["name"]],
           imports: [dep]
         }}
      end

    Registry.encode(Ecosystem.lock_data(@app, packages, %{}))
  end

  defp approve(root, bytes) do
    pin = Registry.hash(bytes)
    File.write!(Path.join(root, "ternlo.lock"), bytes)
    File.write!(Path.join(root, "ternlo.approved"), pin <> "\n")
    System.put_env("TERNLO_APPROVED_LOCK", pin)
  end

  defp check(root), do: SourceAdmission.check(root, @profile, @pins)

  test "only explicit selection accepts the reviewed graph and leaves ordinary checking unchanged",
       c do
    ordinary = fn ->
      assert_raise Mix.Error, ~r/invalid capabilities/, fn -> Ecosystem.verify(c.root) end

      assert {:error, _, _} =
               Project.check(%{"app" => @root_source, "sessions" => @member_source})

      assert {:ok, _} =
               Project.check(%{"plain" => "module plain\npub pure fn keep(x: Int) -> Int { x }"})

      refute "std.provider" in Ternlo.Stdlib.modules()
    end

    ordinary.()
    assert check(c.root) == :source_conformant
    assert {:review, c.lock} == SourceAdmission.review(c.root, @profile)
    assert {:error, :profile} == SourceAdmission.check(c.root, :ordinary, @pins)
    ordinary.()
    assert check(c.root) == :source_conformant
  end

  test "ordinary grant-free package survives profile checks in the same process", c do
    plain = Path.join(c.tmp_dir, "ordinary")
    File.mkdir_p!(Path.join(plain, "src"))

    File.write!(
      Path.join(plain, "ternlo.json"),
      Registry.encode(%{@member | "name" => "plain", "capabilities" => []})
    )

    File.write!(
      Path.join(plain, "src/main.ternlo"),
      "module plain\npub pure fn keep(x: Int) -> Int { x }"
    )

    %{digest: digest} = Ecosystem.resolve(plain)
    File.write!(Path.join(plain, "ternlo.approved"), digest <> "\n")

    for _ <- 1..2 do
      System.put_env("TERNLO_APPROVED_LOCK", digest)
      assert %{digest: ^digest} = Ecosystem.verify(plain)
      assert {:error, :layout} = check(plain)
      System.put_env("TERNLO_APPROVED_LOCK", Registry.hash(c.lock))
      assert :source_conformant = check(c.root)
      assert_raise Mix.Error, ~r/invalid capabilities/, fn -> Ecosystem.verify(c.root) end
    end
  end

  test "permissions and graph failures precede lock checks", c do
    for {dir, manifest, changes} <- [
          {c.root, @app,
           [
             %{"capabilities" => []},
             %{"allow" => %{}},
             %{"allow" => %{"sessions" => []}},
             %{"allow" => %{"sessions" => @caps ++ ["output"]}},
             %{"allow" => %{"sessions" => @caps, "other" => []}},
             %{"dependencies" => %{"sessions" => "^1.0.0"}},
             %{"workspace" => []},
             %{"registry" => "unused"}
           ]},
          {c.member, @member,
           [
             %{"capabilities" => []},
             %{"capabilities" => ["provider_issue"]},
             %{"dependencies" => %{"other" => "1.0.0"}},
             %{"version" => "1.0.1"}
           ]}
        ] do
      path = Path.join(dir, "ternlo.json")

      for change <- changes do
        File.write!(path, Registry.encode(Map.merge(manifest, change)))
        assert check(c.root) == {:error, :policy}
        File.write!(path, Registry.encode(manifest))
        assert check(c.root) == :source_conformant
      end
    end
  end

  test "typed forwarders preserve the original grant and return exactly one Result", c do
    for {dir, src, call, dep} <- [
          {c.root, @root_source, "sessions.verify(g)", "sessions"},
          {c.member, @member_source, "provider.verify(g)", "std.provider"}
        ] do
      path = Path.join(dir, "src/main.ternlo")

      for {from, to, stage} <- [
            {"import " <> dep, "import " <> dep <> " as alternate", :declaration},
            {"VerifyGrant", "Int", :declaration},
            {"pub fn", "pub pure fn", :effect},
            {call, "let _ = " <> call <> "\n " <> call, :result},
            {call, "Ok(())", :forwarding},
            {call, "let alias = g\n " <> String.replace(call, "(g)", "(alias)"), :forwarding},
            {call, "if true { " <> call <> " } else { " <> call <> " }", :forwarding},
            {call, "let x = Some(g)\n " <> call, :forwarding},
            {call, "let r = " <> call <> "\n r", :forwarding},
            {src, src <> "fn extra() { () }", :declaration}
          ] do
        changed = String.replace(src, from, to)
        assert {:ok, _} = Ternlo.parse(changed)
        File.write!(path, changed)
        assert check(c.root) == {:error, stage}
        File.write!(path, src)
        assert check(c.root) == :source_conformant
      end
    end
  end

  test "root cannot import or call the provider and cannot shadow the grant", c do
    path = Path.join(c.root, "src/main.ternlo")

    for {src, stage} <- [
          {String.replace(@root_source, "sessions.verify(g)", "provider.verify(g)"), :type},
          {String.replace(
             @root_source,
             "import sessions",
             "import sessions\nimport std.provider"
           ), :declaration},
          {@root_source <> "type VerifyGrant { Forged }", :declaration},
          {String.replace(@root_source, "sessions.verify(g)", "run(g)"), :forwarding}
        ] do
      assert {:ok, _} = Ternlo.parse(src)
      File.write!(path, src)
      assert check(c.root) == {:error, stage}
      File.write!(path, @root_source)
      assert check(c.root) == :source_conformant
    end
  end

  test "unexpected source or workspace inputs are rejected before review", c do
    for file <- [
          "project.toml",
          "queries.sql",
          "packages/extra",
          "src/extra.ternlo",
          "packages/sessions/src/extra.ternlo"
        ] do
      path = Path.join(c.root, file)
      File.write!(path, "")
      assert SourceAdmission.review(c.root, @profile) == {:error, :layout}
      File.rm!(path)
      assert check(c.root) == :source_conformant
    end
  end

  test "review cannot approve, resolve or rewrite a lock", c do
    lockfile = Path.join(c.root, "ternlo.lock")
    local = Path.join(c.root, "ternlo.approved")
    File.rm!(local)
    File.rm!(lockfile)
    assert {:review, c.lock} == SourceAdmission.review(c.root, @profile)
    refute File.exists?(local) or File.exists?(lockfile)
    assert check(c.root) == {:error, :lock}
    File.write!(lockfile, c.lock)
    assert check(c.root) == {:error, :approval}
    File.write!(local, String.duplicate("0", 64) <> "\n")
    assert check(c.root) == {:error, :approval}
    approve(c.root, c.lock)
    assert check(c.root) == :source_conformant
    File.write!(lockfile, c.lock <> " ")
    assert check(c.root) == {:error, :lock}
    assert File.read!(lockfile) == c.lock <> " "
  end

  test "operator and declaration pins are mandatory even for a locally approved graph", c do
    for pins <- [
          %{},
          Map.delete(@pins, :profile),
          Map.delete(@pins, :declaration),
          %{@pins | profile: :other},
          %{@pins | declaration: Registry.hash("other")}
        ] do
      assert SourceAdmission.check(c.root, @profile, pins) == {:error, :profile}
    end

    System.delete_env("TERNLO_APPROVED_LOCK")
    assert check(c.root) == {:error, :operator}
    System.put_env("TERNLO_APPROVED_LOCK", Registry.hash("other"))
    assert check(c.root) == {:error, :operator}
    System.put_env("TERNLO_APPROVED_LOCK", Registry.hash(c.lock))
    assert check(c.root) == :source_conformant
  end

  test "valid formatting changes still require separately approved bytes", c do
    src = String.replace(@member_source, "g: VerifyGrant", "g:  VerifyGrant")
    File.write!(Path.join(c.member, "src/main.ternlo"), src)
    bytes = lock(@root_source, src)
    refute bytes == c.lock
    assert {:review, bytes} == SourceAdmission.review(c.root, @profile)
    assert check(c.root) == {:error, :lock}
    approve(c.root, bytes)
    assert check(c.root) == :source_conformant
  end

  test "no compilation, target load or host activity on either path", c do
    targets = [:app, :sessions, :"std.provider"]
    for mod <- targets, do: assert(:code.is_loaded(mod) == false)
    # Count compiler and loading calls and any calls into loaded host modules.
    functions = [
      {Ternlo, :parse, 1},
      {Ternlo, :lower, 1},
      {Ternlo.IR, :lower, 2},
      {Ternlo.Backend, :compile, 2},
      {Ternlo, :compile, 1},
      {Ternlo, :emit, 3},
      {Project, :compile, 3},
      {:code, :atomic_load, 1},
      {:code, :load_binary, 3},
      {:code, :load_file, 1}
    ]

    hosts = [
      Ternlo.ProviderCheck,
      Ternlo.ProviderLoader,
      Ternlo.CheckedOTP,
      Ternlo.OTPBroker,
      Ternlo.HandoffBroker,
      Ternlo.LiveHandoff,
      Ternlo.OTPProvider,
      Ternlo.LiveLifecycle,
      Ternlo.CheckedLifecycle,
      Ternlo.Lifecycle,
      Ternlo.OfflineReceipt,
      Ternlo.ValueStore,
      Ternlo.ProcessStore
    ]

    for {mod, _, _} <- functions, do: Code.ensure_loaded!(mod)
    loaded = Enum.filter(hosts, &:code.is_loaded/1)

    watched =
      functions ++
        for mod <- loaded, {f, a} <- mod.module_info(:exports), f != :module_info, do: {mod, f, a}

    trace = :trace.session_create(:source_check, self(), [])

    try do
      for mfa <- watched do
        assert :trace.function(trace, mfa, true, [:call_count]) == 1, inspect(mfa)
      end

      assert check(c.root) == :source_conformant
      assert {:review, c.lock} == SourceAdmission.review(c.root, @profile)

      File.write!(
        Path.join(c.member, "src/main.ternlo"),
        String.replace(@member_source, "provider.verify(g)", "Ok(())")
      )

      assert check(c.root) == {:error, :forwarding}
      assert {:call_count, n} = :trace.info(trace, hd(watched), :call_count)
      assert n > 0

      for mfa <- tl(watched),
          do: assert(:trace.info(trace, mfa, :call_count) == {:call_count, 0}, inspect(mfa))

      assert Enum.filter(hosts, &:code.is_loaded/1) == loaded
      for mod <- targets, do: assert(:code.is_loaded(mod) == false)
    after
      :trace.session_destroy(trace)
    end
  end
end
