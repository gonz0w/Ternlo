Code.require_file("../ops/hosts/provider_check.exs", __DIR__)

defmodule Ternlo.ProviderCheckTest do
  use ExUnit.Case
  alias Ternlo.{ProviderCheck, Registry, Ecosystem, Project}
  @moduletag :tmp_dir
  @caps ["provider_verify"]
  @member %{
    "name" => "member",
    "version" => "1.0.0",
    "dependencies" => %{},
    "capabilities" => @caps
  }
  @root %{@member | "name" => "app", "dependencies" => %{"member" => "1.0.0"}}
        |> Map.merge(%{"workspace" => ["member"], "allow" => %{"member" => @caps}})
  @app """
  module app
  import member
  pub fn run(g: VerifyGrant) -> Result<Unit, ProviderError> { member.verify(g) }
  """
  @lib """
  module member
  import std.provider
  pub fn verify(g: VerifyGrant) -> Result<Unit, ProviderError> { provider.verify(g) }
  """

  setup %{tmp_dir: dir} do
    root = Path.join(dir, "workspace")
    member = Path.join(root, "packages/member")

    for {path, m, src} <- [{root, @root, @app}, {member, @member, @lib}] do
      File.mkdir_p!(Path.join(path, "src"))
      manifest(path, m)
      source(path, src)
    end

    %{root: root, member: member}
  end

  defp manifest(path, m), do: File.write!(Path.join(path, "ternlo.json"), Registry.encode(m))
  defp source(path, s), do: File.write!(Path.join(path, "src/main.ternlo"), s)
  defp approve(root, digest), do: File.write!(Path.join(root, "ternlo.approved"), digest <> "\n")

  test "report only, isolated from ordinary checking in both orders", %{root: root} do
    ordinary =
      "module user\ntype VerifyGrant { Local }\ntype ProviderError { Failed }\nfn keep(g: VerifyGrant) -> VerifyGrant { g }"

    check = fn ->
      assert {:ok, _} = Project.check(%{"user" => ordinary})
      assert {:error, _, _} = Project.check(%{"app" => @app, "member" => @lib})
      assert_raise Mix.Error, ~r/invalid capabilities/, fn -> Ecosystem.resolve(root) end
      refute "std.provider" in Ternlo.Stdlib.modules()
    end

    check.()
    digest = ProviderCheck.resolve(root)
    lock = File.read!(Path.join(root, "ternlo.lock"))
    assert Registry.hash(lock) == digest
    packages = Registry.decode(lock)["packages"]
    assert packages["app"]["dependencies"] == %{"member" => "1.0.0"}
    assert packages["member"]["stdlib"] == ["std.provider"]
    assert packages["member"]["origin"] == "workspace"
    for name <- ["app", "member"], do: assert(packages[name]["capabilities"] == @caps)
    assert digest =~ ~r/^[a-f0-9]{64}$/
    check.()
    approve(root, digest)
    assert ProviderCheck.verify(root) == :ok
    check.()

    assert File.ls!(root) |> Enum.sort() ==
             ~w(packages src ternlo.approved ternlo.json ternlo.lock)
  end

  test "valid revision changes require independent approval and matching operator pin", %{
    root: root,
    member: member
  } do
    first = ProviderCheck.resolve(root)
    assert_raise Mix.Error, ~r/approve lock/, fn -> ProviderCheck.verify(root) end
    approve(root, first)
    assert :ok = ProviderCheck.verify(root)
    source(member, String.replace(@lib, "g:", "g: "))
    assert_raise Mix.Error, ~r/lock mismatch/, fn -> ProviderCheck.verify(root) end
    second = ProviderCheck.resolve(root)
    refute first == second
    assert_raise Mix.Error, ~r/approve lock/, fn -> ProviderCheck.verify(root) end
    approve(root, second)
    old = System.get_env("TERNLO_APPROVED_LOCK")

    on_exit(fn ->
      if old,
        do: System.put_env("TERNLO_APPROVED_LOCK", old),
        else: System.delete_env("TERNLO_APPROVED_LOCK")
    end)

    System.put_env("TERNLO_APPROVED_LOCK", first)
    assert_raise Mix.Error, ~r/operator pin/, fn -> ProviderCheck.verify(root) end
    System.put_env("TERNLO_APPROVED_LOCK", second)
    assert :ok = ProviderCheck.verify(root)
  end

  test "approved lock cannot authorize an edited graph or ordinary execution", %{root: root} do
    digest = ProviderCheck.resolve(root)
    approve(root, digest)
    assert_raise Mix.Error, ~r/invalid capabilities/, fn -> Ecosystem.verify(root) end
    manifest(root, put_in(@root, ["allow", "member"], []))
    assert_raise Mix.Error, ~r/workspace policy/, fn -> ProviderCheck.verify(root) end
    manifest(root, @root)
    source(root, String.replace(@app, "import member", "import member as member"))
    assert_raise Mix.Error, ~r/declaration/, fn -> ProviderCheck.verify(root) end
    source(root, String.replace(@app, "member.verify(g)", "run(g)"))
    assert_raise Mix.Error, ~r/direct call/, fn -> ProviderCheck.verify(root) end
  end

  test "closed workspace policy before resolution", %{root: root, member: member} do
    for change <- [
          %{"allow" => %{}},
          %{"capabilities" => []},
          %{"allow" => %{"member" => @caps ++ ["output"]}},
          %{"workspace" => []},
          %{"registry" => "invalid"},
          %{"dependencies" => %{"other" => "1.0.0"}}
        ] do
      manifest(root, Map.merge(@root, change))
      assert_raise Mix.Error, ~r/workspace policy/, fn -> ProviderCheck.resolve(root) end
    end

    manifest(root, @root)

    for change <- [
          %{"capabilities" => []},
          %{"capabilities" => ["grants"]},
          %{"dependencies" => %{"other" => "1.0.0"}}
        ] do
      manifest(member, Map.merge(@member, change))
      assert_raise Mix.Error, ~r/workspace policy/, fn -> ProviderCheck.resolve(root) end
    end

    manifest(member, @member)
    File.write!(Path.join(member, "src/extra.ternlo"), "module extra")
    assert_raise Mix.Error, ~r/workspace policy/, fn -> ProviderCheck.resolve(root) end
    refute File.exists?(Path.join(root, "ternlo.lock"))
  end

  test "reject original imports and declarations before rewriting", %{root: root, member: member} do
    for bad <- [
          String.replace(@lib, "std.provider", "std.provider as provider"),
          String.replace(@lib, "std.provider", "std.provider.{verify}"),
          String.replace(@lib, "VerifyGrant", "VerifyGrant = g"),
          String.replace(@lib, "pub fn", "fn"),
          @lib <> "pub opaque type Wrapper { value: VerifyGrant }",
          @lib <> "fn extra() { () }",
          @lib <> "type Wrapper { value: VerifyGrant }",
          String.replace(@lib, "module member", "module impostor")
        ] do
      assert {:ok, _} = Ternlo.parse(bad)
      source(member, bad)
      assert_raise Mix.Error, ~r/declaration/, fn -> ProviderCheck.resolve(root) end
    end
  end

  test "both calls are effectful and Results cannot be discarded", %{root: root, member: member} do
    for {dir, src, call} <- [
          {root, @app, "member.verify(g)"},
          {member, @lib, "provider.verify(g)"}
        ] do
      source(dir, String.replace(src, "pub fn", "pub pure fn"))
      assert_raise Mix.Error, ~r/E2001/, fn -> ProviderCheck.resolve(root) end
      source(dir, String.replace(src, call, "let _ = " <> call <> "\n " <> call))
      assert_raise Mix.Error, ~r/E3001/, fn -> ProviderCheck.resolve(root) end
      source(dir, src)
    end
  end

  test "only the typed direct call can return", %{root: root, member: member} do
    for {dir, src, call} <- [
          {root, @app, "member.verify(g)"},
          {member, @lib, "provider.verify(g)"}
        ] do
      for body <- [
            "Ok(())",
            "let alias = g\n " <> String.replace(call, "(g)", "(alias)"),
            "let x = Some(g)\n " <> call,
            "if true { " <> call <> " } else { " <> call <> " }",
            "let r = " <> call <> "\n r"
          ] do
        source(dir, String.replace(src, call, body))
        assert_raise Mix.Error, ~r/direct call/, fn -> ProviderCheck.resolve(root) end
      end

      source(dir, src)
    end
  end
end
