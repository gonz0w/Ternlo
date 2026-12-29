Code.require_file("../ops/hosts/browser_contract.exs", __DIR__)
Code.require_file("../ops/hosts/http_fixture.exs", __DIR__)

defmodule Ternlo.BrowserContractTest do
  use ExUnit.Case
  @moduletag :tmp_dir
  alias Ternlo.{BrowserContract, Ecosystem, HTTPFixture, Project}
  @source File.read!(Path.expand("../ops/hosts/browser_v1.ternlo", __DIR__))
  @get %{
    method: "GET",
    path: "/a",
    query: nil,
    selected: [{"accept", "text/html"}, {"cookie", "demo"}],
    body: "",
    declared: nil,
    header_bytes: 80,
    serial: 42,
    remaining_ms: 750
  }
  @post %{
    @get
    | method: "POST",
      body: "a=1",
      declared: 3,
      selected: [{"content-type", "application/x-www-form-urlencoded"}]
  }
  @defaults [:PrivateNoStore, :RestrictiveCsp, :NoSniff]

  defp workspace(dir, source \\ @source, caps \\ []) do
    File.mkdir_p!(Path.join(dir, "src"))

    File.write!(
      Path.join(dir, "ternlo.json"),
      JSON.encode!(%{name: "browser", version: "0.1.0", dependencies: %{}, capabilities: caps})
    )

    File.write!(Path.join(dir, "src/app.ternlo"), source)
    plan = Ecosystem.resolve(dir)
    Ecosystem.approve(dir, plan.digest)
    {"browser-v1", plan.digest}
  end

  test "checked request and typed reply in a fresh VM", %{tmp_dir: dir} do
    selection = workspace(dir)
    {:ok, [artifact]} = Project.compile(Ecosystem.verify(dir).entries)
    assert {:error, :contract} = HTTPFixture.check(artifact, :"web.app")
    assert {:ok, run} = BrowserContract.prepare(dir, selection)
    assert {:ok, 200, @defaults, {:Html, "<p>hello</p>"}} = run.(@get)
    assert :no_reply = run.(%{@get | query: ""})
    assert {:ok, 200, @defaults, {:Plain, "escaped"}} = run.(%{@get | query: "a%20b"})
    assert {:ok, 404, @defaults, {:Plain, "missing"}} = run.(%{@get | query: "other"})
    assert {:error, :invalid_request} = run.(%{@get | selected: Enum.reverse(@get.selected)})
    assert {:ok, 303, [{:Location, "/greeting"} | @defaults], :Empty} = run.(@post)
    assert {:error, :invalid_request} = run.(%{@post | body: "a=2"})

    assert {:error, :invalid_request} =
             run.(%{@post | selected: @post.selected ++ [{"origin", "https://example.test"}]})
  end

  test "selection, approval, authority and helper set are independent gates", %{tmp_dir: dir} do
    selection = workspace(dir)
    assert {:error, :contract} = BrowserContract.prepare(dir, {"browser-v2", elem(selection, 1)})
    assert {:error, :contract} = BrowserContract.prepare(dir, {"browser-v1", "wrong"})
    File.write!(Path.join(dir, "ternlo.approved"), "")

    assert_raise Mix.Error, ~r/review and approve/, fn ->
      BrowserContract.prepare(dir, selection)
    end

    assert {:error, :contract} = BrowserContract.prepare(dir, workspace(dir, @source, ["output"]))

    File.write!(
      Path.join(dir, "src/extra.ternlo"),
      "module web.extra\npub pure fn other() -> Int { 1 }"
    )

    assert {:error, :contract} = BrowserContract.prepare(dir, workspace(dir))
  end

  test "approved helper executes only from the verified snapshot", %{tmp_dir: dir} do
    helper = Path.join(dir, "src/helper.ternlo")
    File.mkdir_p!(Path.dirname(helper))
    File.write!(helper, ~S|module web.helper
pub pure fn page() -> String { "checked" }
|)

    source =
      @source
      |> String.replace("module web.app", "module web.app\nimport web.helper")
      |> String.replace(~s("<p>hello</p>"), "helper.page()")

    selection = workspace(dir, source)
    assert {:ok, run} = BrowserContract.prepare(dir, selection)
    File.write!(helper, String.replace(File.read!(helper), "checked", "changed"))
    assert_raise Mix.Error, ~r/lock mismatch/, fn -> BrowserContract.prepare(dir, selection) end
    assert {:ok, 200, @defaults, {:Html, "checked"}} = run.(@get)
  end

  test "reject ordinary, generic, opaque and changed public contracts", %{tmp_dir: dir} do
    for {old, new} <- [
          {"pub pure fn handle", "pub fn handle"},
          {"fn handle(", "fn handle<T>("},
          {"pub type BrowserRequest", "pub opaque type BrowserRequest"},
          {"    active: Int,\n    serial: Int,", "    serial: Int,\n    active: Int,"},
          {"Origin(String)", "Origin(Int)"},
          {"AllowBoth,", "AllowBoth, Other,"}
        ] do
      source = String.replace(@source, old, new)
      refute source == @source
      assert {:error, :contract} = BrowserContract.prepare(dir, workspace(dir, source))
    end
  end

  test "strict conversion before dispatch", %{tmp_dir: dir} do
    {:ok, run} = BrowserContract.prepare(dir, workspace(dir))

    for bad <- [<<255>>, "a\r\nb", <<0>>, <<127>>, "a\t", <<194, 133>>] do
      assert {:error, :input} = run.(%{@get | selected: [{"accept", bad}]})
    end

    for bad <- [
          %{@get | selected: [{"origin", "a"}, {"origin", "b"}]},
          %{@get | selected: [{"other", "x"}]},
          %{@get | body: "a"},
          %{@post | declared: nil},
          %{@post | declared: 2},
          %{@post | body: String.duplicate("a", 1025), declared: 1025},
          %{@get | header_bytes: 8193},
          %{@get | path: "/" <> String.duplicate("a", 256)},
          %{@get | serial: 0},
          %{@get | remaining_ms: 0}
        ] do
      assert {:error, :input} = run.(bad)
    end

    assert {:ok, 404, _, _} = run.(%{@get | query: String.duplicate("a", 253)})
    assert {:error, :input} = run.(%{@get | query: String.duplicate("a", 254)})

    assert {:error, :invalid_request} =
             run.(%{@post | body: String.duplicate("x", 1024), declared: 1024})

    assert {:error, :invalid_request} = run.(%{@get | header_bytes: 8192})
  end

  test "typed values can still be invalid replies", %{tmp_dir: dir} do
    for replacement <- ["Send(999, defaults, Empty)", "Send(200, [], Empty)"] do
      source = String.replace(@source, ~S|Send(200, defaults, Html("<p>hello</p>"))|, replacement)
      {:ok, run} = BrowserContract.prepare(dir, workspace(dir, source))
      assert {:error, :invalid_response} = run.(@get)
    end
  end

  test "even an approved external dependency is outside this profile", %{tmp_dir: dir} do
    root = Path.expand("../../examples/rest-packages", __DIR__)
    File.cp_r!(root, dir)
    plan = Ecosystem.verify(dir)
    assert map_size(plan.all) > 1
    assert {:error, :contract} = BrowserContract.prepare(dir, {"browser-v1", plan.digest})
  end

  test "Location must be local, canonical and on an empty POST redirect", %{tmp_dir: dir} do
    for path <- ["https://example.test", "//other", "/a/../b", "/%2f", "/p?x", "/p#x"] do
      source = String.replace(@source, "/greeting", path)
      {:ok, run} = BrowserContract.prepare(dir, workspace(dir, source))
      assert {:error, :invalid_response} = run.(@post)
    end
  end

  test "405 Allow must exclude the rejected method", %{tmp_dir: dir} do
    for allow <- ["AllowPost", "AllowGet", "AllowBoth"] do
      source = String.replace(@source, "Send(404, defaults", "Send(405, [#{allow}, ..defaults]")
      {:ok, run} = BrowserContract.prepare(dir, workspace(dir, source))
      result = run.(%{@get | query: "other"})

      if allow == "AllowPost" do
        assert {:ok, 405, [:AllowPost | @defaults], {:Plain, "missing"}} = result
      else
        assert {:error, :invalid_response} = result
      end
    end
  end

  test "response cap counts encoded bytes", %{tmp_dir: dir} do
    for extra <- ["", "x"] do
      text = String.duplicate("é", 2048) <> extra

      {:ok, run} =
        BrowserContract.prepare(
          dir,
          workspace(dir, String.replace(@source, "<p>hello</p>", text))
        )

      if extra == "" do
        assert {:ok, 200, @defaults, {:Html, ^text}} = run.(@get)
      else
        assert {:error, :invalid_response} = run.(@get)
      end
    end
  end
end
