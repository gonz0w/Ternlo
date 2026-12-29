Code.require_file("feedback_fixture.exs", __DIR__)
Code.require_file("browser_loopback.exs", __DIR__)
ExUnit.start()
Mix.start()
:ok = Application.load(:ternlo)

defmodule FeedbackLoopbackTest do
  use ExUnit.Case
  alias Ternlo.{BrowserLoopback, Feedback, FeedbackFixture}
  @moduletag :tmp_dir
  @ip {127, 0, 0, 1}
  @form "csrf=proof-a&message=Good+morning"
  @fields [
    {"origin", "https://example.test"},
    {"cookie", "session=member-a"},
    {"content-type", "application/x-www-form-urlencoded"}
  ]
  @headers "Host: 127.0.0.1\r\n" <>
             Enum.map_join(@fields, fn {k, v} -> "#{k}: #{v}\r\n" end) <>
             "Content-Length: #{byte_size(@form)}\r\n\r\n"
  @post "POST /feedback HTTP/1.1\r\n" <> @headers <> @form
  @lookup %{
    method: "POST",
    path: "/feedback",
    query: nil,
    selected: @fields,
    body: @form,
    declared: byte_size(@form),
    header_bytes: byte_size(@headers)
  }

  test "one isolated wire scenario", %{tmp_dir: dir} do
    [scenario] = System.argv()
    selection = {"browser-feedback-v1", FeedbackFixture.workspace(dir)}
    {:ok, gate} = Feedback.start_link(dir, selection, :synthetic_board, self())
    ref = make_ref()
    {:ok, listener} = BrowserLoopback.start_feedback(ref, 0, gate, self(), mode(scenario))
    Process.monitor(listener)
    on_exit(fn -> BrowserLoopback.stop(ref) end)
    {@ip, port} = :ranch.get_addr(ref)
    exercise(scenario, gate, port, ref)
  end

  defp connect(port, wire) do
    {:ok, socket} = :gen_tcp.connect(@ip, port, [:binary, active: false], 1000)
    :ok = :gen_tcp.send(socket, wire)
    socket
  end

  @get "GET /greeting HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
  defp mode(name) when name in ["reconcile", "late"], do: :after_commit

  defp mode(name) when name in ["cancel", "expiry", "shutdown", "output", "loss"],
    do: :before_commit

  defp mode("stalled"), do: :hold_cleanup
  defp mode("early"), do: :before_dispatch
  defp mode(_), do: :run

  defp read(socket, acc) do
    case :gen_tcp.recv(socket, 0, 3000) do
      {:ok, data} -> read(socket, acc <> data)
      {:error, :closed} -> acc
      {:error, :econnreset} -> acc
    end
  end

  defp response(socket, code) do
    assert_receive {:reserved, id, serial, _, connection}, 500
    data = read(socket, "")
    assert_receive {:released, ^id, _}, 500
    refute Process.alive?(connection)
    assert String.starts_with?(data, "HTTP/1.1 #{code} ")
    [head, body] = :binary.split(data, "\r\n\r\n")
    assert head =~ "x-request-id: req-#{serial}"
    assert head =~ "cache-control: private, no-store"
    assert head =~ "x-content-type-options: nosniff"

    assert head =~
             "content-security-policy: default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"

    assert head =~ "content-length: #{byte_size(body)}"
    {head, body}
  end

  defp exercise("reconcile", gate, port, _) do
    s = connect(port, @post)
    assert_receive {:dispatch, _}, 500
    assert_receive {:committed, id}, 500
    assert {:error, :timeout} = :gen_tcp.recv(s, 0, 40)
    :ok = :gen_tcp.close(s)
    assert_receive {:released, ^id, :silent}, 500
    assert :committed = Feedback.lookup(gate, @lookup)

    assert %{attempts: 1, board: ["Good morning"], record: {:committed, _, "Good morning"}} =
             Feedback.snapshot(gate)

    refute_received {:dispatch, _}
    refute_received {:committed, _}
  end

  defp exercise("early", gate, port, _) do
    s = connect(port, @post)
    assert_receive {:ready, id, handler}, 500
    :ok = :gen_tcp.close(s)
    assert_receive {:released, ^id, :silent}, 500
    refute Process.alive?(handler)
    refute_received {:dispatch, _}
    assert %{attempts: 0, board: []} = Feedback.snapshot(gate)
  end

  defp exercise("cancel", gate, port, _) do
    s = connect(port, @post)
    assert_receive {:reserved, id, _, _, conn}, 500
    assert_receive {:ready, ^id, worker}, 500
    connection = Process.monitor(conn)
    monitor = Process.monitor(worker)
    owner = Feedback.owner(gate)
    :ok = :sys.suspend(owner)

    try do
      :ok = :gen_tcp.close(s)
      assert_receive {:DOWN, ^monitor, :process, ^worker, :killed}, 300
      assert_receive {:DOWN, ^connection, :process, ^conn, _}, 300
      # Ranch can accept a connection now, but cleanup is still pending.
      assert read(connect(port, @get), "") == ""
      refute_received {:reserved, _, _, _, _}
      refute_received {:released, _, _}
    after
      :sys.resume(owner)
    end

    assert_receive {:released, ^id, :silent}, 500
    assert :cancelled = Feedback.lookup(gate, @lookup)
    assert %{attempts: 1, board: []} = Feedback.snapshot(gate)
    {_, "hello"} = response(connect(port, @get), 200)
    refute_received {:committed, _}
  end

  defp exercise("success", gate, port, _) do
    [head, body] = :binary.split(@post, "\r\n\r\n")
    s = connect(port, head <> "\r\n\r\n")
    refute_receive {:dispatch, _}, 40
    :ok = :gen_tcp.send(s, body)
    {headers, ""} = response(s, 303)
    assert headers =~ "location: /greeting"
    assert_receive {:dispatch, _}
    assert_receive {:committed, _}
    refute_received {:dispatch, _}
    {h, "<p>hello</p>"} = response(connect(port, String.replace(@get, "greeting", "html")), 200)
    assert h =~ "content-type: text/html; charset=utf-8"
    {h, "method"} = response(connect(port, String.replace(@get, "greeting", "feedback")), 405)
    assert h =~ "allow: POST"
    assert %{attempts: 1, board: ["Good morning"]} = Feedback.snapshot(gate)
  end

  defp exercise("guards", gate, port, _) do
    response(
      connect(port, String.replace(@post, "Content-Length: 33", "Content-Length: 1025")),
      413
    )

    refute_received {:dispatch, _}

    for {wire, status} <- [
          {String.replace(@post, "proof-a", "proof-b"), 403},
          {String.replace(@post, "morning", "%ZZning"), 400},
          {String.replace(@post, "/feedback", "/a"), 500}
        ] do
      {head, "Request failed"} = response(connect(port, wire), status)
      refute head =~ "location:"
      assert_receive {:dispatch, _}
    end

    assert %{attempts: 0, board: []} = Feedback.snapshot(gate)
  end

  defp exercise("partial", gate, port, _) do
    s = connect(port, binary_part(@post, 0, byte_size(@post) - 3))
    assert_receive {:reserved, id, _, _, _}, 500
    assert read(s, "") == ""
    assert_receive {:released, ^id, :silent}, 500
    refute_received {:dispatch, _}
    assert %{attempts: 0, board: []} = Feedback.snapshot(gate)
    response(connect(port, @get), 200)
  end

  defp exercise(which, gate, port, _) when which in ["expiry", "late"] do
    s = connect(port, binary_part(@post, 0, byte_size(@post) - 1))
    assert_receive {:reserved, id, _, until, _}, 500
    Process.sleep(700)
    :ok = :gen_tcp.send(s, "g")

    if which == "expiry" do
      assert_receive {:ready, ^id, _}, 500
    else
      assert_receive {:committed, ^id}, 500
    end

    assert read(s, "") == ""
    assert_receive {:released, ^id, :silent}, 500
    assert (System.monotonic_time(:millisecond) - until) in -50..400

    assert Feedback.lookup(gate, @lookup) ==
             if(which == "expiry", do: :cancelled, else: :committed)

    assert %{attempts: 1} = Feedback.snapshot(gate)
    response(connect(port, @get), 200)
  end

  defp exercise("shutdown", gate, port, ref) do
    s = connect(port, @post)
    assert_receive {:reserved, id, _, _, _}, 500
    assert_receive {:ready, ^id, worker}, 500
    {:ok, io} = StringIO.open("")
    :ok = BrowserLoopback.wait(ref, io)
    assert_receive {:released, ^id, :silent}, 700
    refute Process.alive?(worker)
    assert read(s, "") == ""
    assert :cancelled = Feedback.lookup(gate, @lookup)
    {:ok, _} = BrowserLoopback.start_feedback(ref, port, gate, self(), :run)
    response(connect(port, @get), 200)
    :ok = BrowserLoopback.stop(ref)
  end

  defp exercise(which, gate, port, _) when which in ["stalled", "loss"] do
    s = connect(port, @post)

    if which == "loss" do
      assert_receive {:ready, id, _}, 500
      Process.exit(Feedback.owner(gate), :kill)
      assert_receive {:failed, ^id, :owner_lost}, 700
    else
      assert_receive {:drained, id}, 500
      assert_receive {:failed, ^id, :cleanup_timeout}, 800
    end

    assert read(s, "") == ""
    refute Feedback.owner(gate)
    assert_receive {:DOWN, _, :process, _, _}, 800
    assert {:error, :econnrefused} = :gen_tcp.connect(@ip, port, [:binary, active: false], 500)
    refute_received {:released, _, _}
  end

  defp exercise("output", gate, port, _) do
    s = connect(port, @post)
    assert_receive {:reserved, id, _, _, conn}, 500
    assert_receive {:ready, ^id, worker}, 500
    true = :erlang.suspend_process(conn)

    try do
      send(conn, {{conn, 1}, {:feedback, make_ref(), :silent}})
      send(worker, :continue)
      assert_receive {:drained, ^id}, 500
      assert_receive {:output, ^id}, 500
      # A cancelled watchdog can already have a timeout in the mailbox.
      send(gate, {:timeout, id})
      send(gate, {:ack, id})
      assert :committed = Feedback.lookup(gate, @lookup)
      refute_received {:output, ^id}
      assert {:error, :busy} = Feedback.submit(gate, @lookup)
      refute_received {:released, _, _}
    after
      if Process.alive?(conn), do: :erlang.resume_process(conn)
    end

    data = read(s, "")
    assert data =~ "HTTP/1.1 303 "
    assert_receive {:released, ^id, :finished}
    response(connect(port, @get), 200)
  end
end
