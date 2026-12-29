Code.require_file("browser_contract.exs", __DIR__)
Code.require_file("feedback.exs", __DIR__)
ExUnit.start()
Mix.start()
:ok = Application.load(:ternlo)

defmodule FeedbackScenario do
  use ExUnit.Case
  alias Ternlo.{BrowserContract, Ecosystem, Feedback}
  @text "Good morning"
  @post "csrf=proof-a&message=Good+morning"
  @headers [
    {"origin", "https://example.test"},
    {"cookie", "session=member-a"},
    {"content-type", "application/x-www-form-urlencoded"}
  ]
  @request %{
    method: "POST",
    path: "/feedback",
    query: nil,
    selected: @headers,
    body: @post,
    declared: byte_size(@post),
    header_bytes: 160
  }

  defp workspace(dir) do
    File.mkdir_p!(Path.join(dir, "src"))

    File.write!(
      Path.join(dir, "ternlo.json"),
      JSON.encode!(%{name: "feedback", version: "0.1.0", dependencies: %{}, capabilities: []})
    )

    types =
      File.read!(Path.join(__DIR__, "browser_v1.ternlo"))
      |> String.split("pub pure fn handle")
      |> hd()

    encoded = "csrf=proof-a&message=Good%20morning" |> :binary.bin_to_list() |> Enum.join(", ")

    source = """
    pub type Decision {
        Respond(BrowserReply),
        SubmitFeedback(String),
    }

    pub pure fn handle(req: BrowserRequest, deadline: Deadline) -> Result<Decision, ServiceError> {
        let defaults = [PrivateNoStore, RestrictiveCsp, NoSniff]
        match req.method {
            Get => Ok(Respond(Send(200, defaults, Plain("hello")))),
            Post => if req.path == bytes[47, 97] {
                Ok(Respond(Send(303, [Location("/greeting"), ..defaults], Empty)))
            } else if req.path == bytes[47, 98] {
                Ok(Respond(Send(204, defaults, Empty)))
            } else if req.path == bytes[47, 99] {
                Ok(Respond(Send(200, defaults, Plain("saved"))))
            } else if req.body == bytes[#{encoded}] {
                Ok(SubmitFeedback("changed"))
            } else {
                Ok(SubmitFeedback("Good morning"))
            },
        }
    }
    """

    File.write!(Path.join(dir, "src/app.ternlo"), types <> source)
    plan = Ecosystem.resolve(dir)
    Ecosystem.approve(dir, plan.digest)
    plan.digest
  end

  test "one isolated checked feedback scenario" do
    [scenario, dir] = System.argv()
    digest = workspace(dir)
    assert {:error, :contract} = BrowserContract.load(dir, {"browser-v1", digest})
    selection = {"browser-feedback-v1", digest}
    assert {:error, :contract} = BrowserContract.load(dir, selection)
    assert {:error, :contract} = Feedback.start_link(dir, selection, nil, self())

    assert {:error, :contract} =
             Feedback.start_link(dir, {"browser-v1", digest}, :synthetic_board, self())

    assert {:error, :contract} =
             Feedback.start_link(dir, {"browser-feedback-v1", "wrong"}, :synthetic_board, self())

    {:ok, gate} = Feedback.start_link(dir, selection, :synthetic_board, self())
    exercise(scenario, gate)
  end

  defp exercise("reconcile", gate) do
    observer = self()

    caller =
      spawn(fn ->
        {:ok, id} = Feedback.submit(gate, @request, :after_commit)
        send(observer, {:submitted, id})

        receive do
          :disconnect -> :ok
        end
      end)

    assert_receive {:submitted, id}
    assert_receive {:dispatch, _}
    assert_receive {:committed, ^id}
    send(caller, :disconnect)
    assert_receive {:cleaned, ^id, :silent}
    assert :committed = Feedback.lookup(gate, @request)
    assert :denied = Feedback.lookup(gate, %{@request | header_bytes: 8193})
    assert :denied = Feedback.lookup(gate, %{@request | selected: nil})
    assert :denied = Feedback.lookup(gate, %{@request | selected: [{"cookie", "demo"} | :bad]})
    assert :committed = Feedback.lookup(gate, @request)
    assert :denied = Feedback.lookup(gate, body("csrf=proof-a&message=changed"))
    assert :denied = Feedback.lookup(gate, %{@request | selected: tl(@headers)})
    assert {:ok, repeat} = Feedback.submit(gate, @request)
    assert_receive {:cleaned, ^repeat, {303, "/greeting"}}
    assert_receive {:dispatch, _}
    refute_received {:dispatch, _}
    refute_received {:committed, _}
    Feedback.revoke(gate)
    assert :denied = Feedback.lookup(gate, @request)
    assert %{board: [@text], attempts: 1} = Feedback.snapshot(gate)
  end

  defp exercise("success", gate) do
    {:ok, id} = Feedback.submit(gate, @request)
    assert_receive {:dispatch, _}
    assert_receive {:committed, ^id}
    assert_receive {:cleaned, ^id, {303, "/greeting"}}

    assert %{record: {:committed, _, @text}, board: [@text], attempts: 1} =
             Feedback.snapshot(gate)

    {:ok, read} = Feedback.submit(gate, get())
    assert_receive {:dispatch, _}
    assert_receive {:cleaned, ^read, {200, "hello"}}
    refute_received {:dispatch, _}
    assert %{board: [@text], attempts: 1} = Feedback.snapshot(gate)
  end

  defp exercise("stale", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :before_dispatch)
    assert_receive {:ready, ^id, handler}
    Feedback.cancel(gate, id)
    assert_receive {:cleaned, ^id, :silent}
    refute_received {:dispatch, _}
    assert %{attempts: 0} = Feedback.snapshot(gate)
    {:ok, next} = Feedback.submit(gate, @request, :before_commit)
    assert_receive {:ready, ^next, worker}
    send(gate, {:done, id, handler, {:submit, @text}})
    send(gate, {:done, id, worker, :prepared})
    send(gate, {:ack, id})
    Feedback.cancel(gate, id)
    assert %{attempts: 1, board: [], record: :pending} = Feedback.snapshot(gate)
    send(worker, :continue)
    assert_receive {:cleaned, ^next, {303, "/greeting"}}
    refute_received {:cleaned, _, _}
  end

  defp exercise("worker", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :before_commit)
    assert_receive {:ready, ^id, worker}
    Process.exit(worker, :kill)
    assert_receive {:cleaned, ^id, {500, _}}
    assert %{record: :cancelled, attempts: 1, board: []} = Feedback.snapshot(gate)
    {:ok, read} = Feedback.submit(gate, get())
    assert_receive {:cleaned, ^read, {200, "hello"}}
  end

  defp exercise("combined", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :before_commit)
    assert_receive {:ready, ^id, worker}
    board = Feedback.owner(gate)
    :ok = :sys.suspend(board)
    Process.exit(worker, :kill)
    assert_receive {:failed, ^id, :cleanup_timeout}, 800
    refute Process.alive?(board)
    assert {:error, :closed} = Feedback.submit(gate, get())
  end

  defp exercise("suspended", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :before_commit)
    assert_receive {:ready, ^id, worker}
    board = Feedback.owner(gate)
    :ok = :sys.suspend(board)
    Feedback.cancel(gate, id)
    assert_receive {:failed, ^id, :cleanup_timeout}, 800
    refute Process.alive?(worker)
    refute Process.alive?(board)
    assert {:error, :closed} = Feedback.submit(gate, get())
  end

  defp exercise("guards", gate) do
    for path <- ["/a", "/b", "/c"] do
      {:ok, id} = Feedback.submit(gate, %{@request | path: path})
      assert_receive {:cleaned, ^id, {500, _}}
    end

    # The handler returns altered text for an otherwise eligible form.
    {:ok, forged} = Feedback.submit(gate, body("csrf=proof-a&message=Good%20morning"))
    assert_receive {:cleaned, ^forged, {403, _}}

    for bad <- [
          %{@request | query: ""},
          %{@request | selected: tl(@headers)},
          %{@request | selected: List.replace_at(@headers, 1, {"cookie", "session=other"})},
          body("csrf=proof-b&message=Good+morning"),
          body("csrf=proof-a&message=%ZZ"),
          body("csrf=proof-a&message="),
          body("csrf=proof-a&message=changed"),
          body(@post <> "&message=extra")
        ] do
      {:ok, id} = Feedback.submit(gate, bad)
      assert_receive {:cleaned, ^id, {code, _}}
      assert code in [400, 403, 422]
    end

    {:ok, id} = Feedback.submit(gate, get())
    assert_receive {:cleaned, ^id, {200, "hello"}}
    Feedback.revoke(gate)
    {:ok, id} = Feedback.submit(gate, @request)
    assert_receive {:cleaned, ^id, {403, _}}
    assert %{attempts: 0, board: []} = Feedback.snapshot(gate)
  end

  defp exercise("ordering", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :before_commit)
    assert_receive {:ready, ^id, worker}
    assert {:error, :busy} = Feedback.submit(gate, @request)
    Feedback.revoke(gate)
    send(worker, :continue)
    assert_receive {:cleaned, ^id, {403, _}}
    assert %{attempts: 1, board: [], record: :cancelled} = Feedback.snapshot(gate)
    refute Process.alive?(worker)
  end

  defp exercise("cleanup", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :before_commit)
    assert_receive {:ready, ^id, worker}
    Feedback.cancel(gate, id)
    assert_receive {:cleaned, ^id, :silent}
    refute Process.alive?(worker)
    assert :cancelled = Feedback.lookup(gate, @request)
    {:ok, repeat} = Feedback.submit(gate, @request)
    assert_receive {:cleaned, ^repeat, {403, _}}
    assert %{attempts: 1, board: []} = Feedback.snapshot(gate)
  end

  defp exercise("expiry", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :before_commit, 150)
    assert_receive {:ready, ^id, worker}
    assert_receive {:cleaned, ^id, :silent}, 700
    refute Process.alive?(worker)
    assert :cancelled = Feedback.lookup(gate, @request)
    assert %{attempts: 1, board: []} = Feedback.snapshot(gate)
  end

  defp exercise("postexpiry", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :after_commit, 250)
    assert_receive {:committed, ^id}, 200
    assert_receive {:cleaned, ^id, :silent}, 700
    assert :committed = Feedback.lookup(gate, @request)
    assert %{board: [@text], attempts: 1} = Feedback.snapshot(gate)
    refute_received {:committed, _}
  end

  defp exercise("shutdown", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :before_commit)
    assert_receive {:ready, ^id, worker}
    monitor = Process.monitor(worker)
    owner = Feedback.owner(gate)
    :ok = GenServer.stop(gate)
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}, 500
    refute Process.alive?(owner)
  end

  defp exercise("loss", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :before_commit)
    assert_receive {:ready, ^id, worker}
    Process.exit(Feedback.owner(gate), :kill)
    assert_receive {:failed, ^id, :owner_lost}, 700
    refute Process.alive?(worker)
    assert :unknown = Feedback.lookup(gate, @request)
    assert {:error, :closed} = Feedback.submit(gate, @request)
  end

  defp exercise("stalled", gate) do
    {:ok, id} = Feedback.submit(gate, @request, :hold_cleanup)
    assert_receive {:committed, ^id}
    assert_receive {:drained, ^id}
    assert {:error, :busy} = Feedback.submit(gate, @request)
    assert_receive {:failed, ^id, :cleanup_timeout}, 800
    assert {:error, :closed} = Feedback.submit(gate, @request)
  end

  defp get,
    do: %{@request | method: "GET", path: "/greeting", selected: [], body: "", declared: nil}

  defp body(bytes), do: %{@request | body: bytes, declared: byte_size(bytes)}
end
