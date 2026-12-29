Code.require_file("browser_contract.exs", __DIR__)
Code.require_file("feedback_fixture.exs", __DIR__)
Code.require_file("feedback.exs", __DIR__)
ExUnit.start()
Mix.start()
:ok = Application.load(:ternlo)

defmodule WebModulesTest do
  use ExUnit.Case
  @moduletag :tmp_dir
  alias Ternlo.{BrowserContract, Ecosystem, Feedback, FeedbackFixture, Registry}
  @profile "browser-feedback-web-v1"

  # Review the inputs at gonz0w/Ternlo-Web abcf1ea before changing these pins.
  @pins %{
    "http" => "7b2794d3771e4abdfd7a90ce78c6ee2e0480a4a813e7962f147c551e51728dec",
    "routes" => "7dc9ca8156465a83e6af2f301317d520d6a7503531e2aa1eb262f916db077741"
  }

  defp modules([]) do
    %{
      "http" => """
      module web.http
      import web.routes
      pub pure fn request_id(n: Int) -> Option<Int> {
          if routes.enabled(n) { Some(n) } else { None }
      }
      """,
      "routes" => """
      module web.routes
      pub pure fn enabled(n: Int) -> Bool { n > 0 }
      pub pure fn segment(raw: Bytes) -> Option<String> {
          if raw == bytes[97, 37, 50, 68, 98] { Some("a-b") } else { None }
      }
      pub pure fn string(value: String) -> String { value }
      """
    }
  end

  defp modules([src]) do
    for {name, sha} <- @pins, into: %{} do
      source = File.read!(Path.join(src, name <> ".ternlo"))
      assert Registry.hash(source) == sha
      {name, source}
    end
  end

  defp workspace(dir, modules) do
    FeedbackFixture.workspace(dir)
    app = Path.join(dir, "src/app.ternlo")
    types = File.read!(app) |> String.split("pub pure fn handle") |> hd()

    handler = """
    pub pure fn handle(req: BrowserRequest, deadline: Deadline) -> Result<Decision, ServiceError> {
        let defaults = [PrivateNoStore, RestrictiveCsp, NoSniff]
        match http.request_id(req.serial) {
            None => Err(ServiceError.InvalidRequest),
            Some(id) => match req.query {
                None => Err(ServiceError.InvalidRequest),
                Some(raw) => match routes.segment(raw) {
                    None => Err(ServiceError.InvalidRequest),
                    Some(part) => Ok(Respond(Send(200, defaults, Plain(routes.string(part))))),
                },
            },
        }
    }
    """

    source =
      String.replace(
        types,
        "module web.app",
        "module web.app\nimport web.http\nimport web.routes"
      ) <> handler

    File.write!(app, source)
    for {name, body} <- modules, do: File.write!(Path.join(dir, "src/#{name}.ternlo"), body)
    approve(dir)
  end

  defp approve(dir) do
    plan = Ecosystem.resolve(dir)
    Ecosystem.approve(dir, plan.digest)
    {@profile, plan.digest}
  end

  defp load(dir, selection), do: BrowserContract.load_feedback(dir, selection, :synthetic_board)

  test "checked feedback traverses both Web modules", %{tmp_dir: dir} do
    case System.argv() do
      ["collision"] -> collision(dir)
      ["reject"] -> reject(dir)
      args -> exercise(dir, workspace(dir, modules(args)))
    end
  end

  defp collision(dir) do
    selection = workspace(dir, modules([]))
    {:ok, artifacts} = Ternlo.Project.compile(Ecosystem.verify(dir).entries)
    routes = Enum.find(artifacts, &(&1.name == "web.routes"))
    assert {:module, :"web.routes"} = :code.load_binary(:"web.routes", ~c"preloaded", routes.beam)
    assert {:error, :contract} = load(dir, selection)
    assert :non_existing = :code.which(:"web.app")
    assert :non_existing = :code.which(:"web.http")
  end

  defp reject(dir) do
    # Use a valid entry with deliberately different companion sets so the
    # compiler can succeed and the host itself must reject each selection.
    for names <- [
          [],
          ["http"],
          ["routes"],
          ["helper"],
          ["http", "helper"],
          ["http", "routes", "extra"]
        ] do
      root = Path.join(dir, "set-" <> Enum.join(names, "-"))
      FeedbackFixture.workspace(root)

      for name <- names do
        File.write!(
          Path.join(root, "src/#{name}.ternlo"),
          "module web.#{name}\npub pure fn x() -> Int { 1 }\n"
        )
      end

      assert {:error, :contract} = load(root, approve(root))
    end

    {@profile, digest} = selection = workspace(dir, modules([]))
    assert {:error, :contract} = load(dir, {"browser-feedback-v1", digest})
    assert {:error, :contract} = BrowserContract.load(dir, {"browser-v1", digest})
    assert {:error, :contract} = load(dir, {@profile, "wrong"})
    assert {:error, :contract} = BrowserContract.load_feedback(dir, selection, nil)
    File.write!(Path.join(dir, "ternlo.approved"), "")
    assert_raise Mix.Error, ~r/review and approve/, fn -> load(dir, selection) end
    Ecosystem.approve(dir, digest)
    File.write!(Path.join(dir, "src/routes.ternlo"), "\n", [:append])
    assert_raise Mix.Error, ~r/lock mismatch/, fn -> load(dir, selection) end
    app = Path.join(dir, "src/app.ternlo")
    original = File.read!(app)
    File.write!(app, String.replace(original, "pub pure fn handle", "pub fn handle"))
    assert {:error, :contract} = load(dir, approve(dir))
    File.write!(app, original)

    File.write!(
      Path.join(dir, "ternlo.json"),
      JSON.encode!(%{
        name: "feedback",
        version: "0.1.0",
        dependencies: %{},
        capabilities: ["output"]
      })
    )

    assert {:error, :contract} = load(dir, approve(dir))

    for mod <- [:"web.app", :"web.http", :"web.routes"],
        do: assert(:non_existing == :code.which(mod))
  end

  defp exercise(dir, selection) do
    assert {:ok, gate} = Feedback.start_link(dir, selection, :synthetic_board, self())

    request = %{
      method: "GET",
      path: "/",
      query: "a%2Db",
      selected: [],
      body: "",
      declared: nil,
      header_bytes: 32
    }

    {:ok, id} = Feedback.submit(gate, request)
    assert_receive {:cleaned, ^id, {200, "a-b"}}, 500
    {:ok, bad} = Feedback.submit(gate, %{request | query: "a%2Fb"})
    assert_receive {:cleaned, ^bad, {400, _}}, 500
    assert %{attempts: 0, board: []} = Feedback.snapshot(gate)
  end
end
