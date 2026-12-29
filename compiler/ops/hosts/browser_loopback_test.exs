Code.require_file("browser_loopback.exs", __DIR__)
ExUnit.start()

defmodule BrowserLoopbackTest do
  use ExUnit.Case
  alias Ternlo.BrowserLoopback, as: Loopback
  @ip {127, 0, 0, 1}
  @host "Host: 127.0.0.1\r\n"
  @form "Content-Type: application/x-www-form-urlencoded\r\n"
  setup_all do
    Mix.start()
    :ok = Application.load(:ternlo)

    dir =
      Path.join(System.tmp_dir!(), "browser-#{Base.url_encode64(:crypto.strong_rand_bytes(12))}")

    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    File.mkdir!(Path.join(dir, "src"))

    File.write!(
      Path.join(dir, "ternlo.json"),
      JSON.encode!(%{name: "browser", version: "0.1.0", dependencies: %{}, capabilities: []})
    )

    types =
      File.read!(Path.join(__DIR__, "browser_v1.ternlo"))
      |> String.split("pub pure fn handle")
      |> hd()

    source = """
    pure fn spin(n: Int) -> Result<BrowserReply, ServiceError> {
        spin(n)
    }

    pub pure fn handle(req: BrowserRequest, deadline: Deadline) -> Result<BrowserReply, ServiceError> {
        let defaults = [PrivateNoStore, RestrictiveCsp, NoSniff]
        if req.active != 1 || req.serial < 1 || req.remaining_ms < 1 || req.remaining_ms > 2000 {
            Err(ServiceError.InvalidRequest)
        } else {
            match req.method {
                Get => if req.path == bytes[47, 115] {
                    spin(1)
                } else if req.path == bytes[47, 102] {
                    Ok(Send(405, [AllowPost, ..defaults], Plain("method")))
                } else if req.path == bytes[47, 98] {
                    Ok(Send(200, defaults, Plain("#{String.duplicate("x", 4097)}")))
                } else if req.path == bytes[47, 97, 37, 50, 70, 47] && req.query == Some(bytes[97, 63, 98]) && req.target_bytes == 10 && req.selected == [Origin("demo"), Cookie("a=b; c=d"), Accept("text/html")] {
                    Ok(Send(200, defaults, Html("<p>hello</p>")))
                } else if req.path == bytes[47] {
                    match req.query {
                        None => Ok(Send(204, defaults, Empty)),
                        Some(q) => if q == bytes[] { Ok(NoReply) } else { Ok(Send(404, defaults, Plain("missing"))) },
                    }
                } else {
                    Ok(Send(404, defaults, Plain("missing")))
                },
                Post => if req.path == bytes[47, 98] {
                    Ok(Send(303, [Location("//private"), ..defaults], Empty))
                } else if req.body == bytes[97, 61, 49, 43, 50] && req.declared == Some(5) && req.selected == [ContentType("application/x-www-form-urlencoded")] && req.target_bytes == 9 {
                    Ok(Send(303, [Location("/greeting"), ..defaults], Empty))
                } else if req.declared == Some(1024) {
                    Ok(Send(200, defaults, Plain("#{String.duplicate("x", 4096)}")))
                } else {
                    Err(ServiceError.InvalidRequest)
                },
            }
        }
    }
    """

    File.write!(Path.join(dir, "src/app.ternlo"), types <> source)
    plan = Ternlo.Ecosystem.resolve(dir)
    Ternlo.Ecosystem.approve(dir, plan.digest)
    assert {:error, :contract} = Loopback.prepare(dir, {"other", plan.digest})
    assert {:error, :contract} = Loopback.prepare(dir, {"browser-v1", "wrong"})
    assert {:ok, start} = Loopback.prepare(dir, {"browser-v1", plan.digest})
    %{start: start}
  end

  setup %{start: start} do
    ref = make_ref()
    {:ok, _} = start.(ref, 0, self())
    on_exit(fn -> Loopback.stop(ref) end)
    assert {@ip, port} = :ranch.get_addr(ref)
    %{ref: ref, port: port}
  end

  defp connect(port) do
    {:ok, socket} = :gen_tcp.connect(@ip, port, [:binary, active: false], 1000)
    socket
  end

  defp read(socket, data \\ "") do
    case :gen_tcp.recv(socket, 0, 3000) do
      {:ok, bytes} -> read(socket, data <> bytes)
      {:error, :closed} -> data
    end
  end

  defp post(n),
    do: "POST /feedback HTTP/1.1\r\n" <> @host <> @form <> "Content-Length: #{n}\r\n\r\n"

  test "coalesced and split POST each dispatch once and return a local empty 303", %{port: port} do
    for parts <- [[post(5) <> "a=1+2"], [post(5), "a=", "1+2"]] do
      socket = connect(port)

      for part <- parts do
        :ok = :gen_tcp.send(socket, part)
        if length(parts) > 1 and part != "1+2", do: refute_receive({:dispatch, _}, 30)
      end

      reply = read(socket)
      assert reply =~ "HTTP/1.1 303 "
      assert reply =~ "\r\nlocation: /greeting\r\n"
      assert String.ends_with?(reply, "\r\n\r\n")
      assert_receive {:dispatch, _}
      refute_received {:dispatch, _}
    end
  end

  defp get(path, fields \\ ""), do: "GET #{path} HTTP/1.1\r\n" <> @host <> fields <> "\r\n"

  defp exchange(port, wire) do
    s = connect(port)
    :ok = :gen_tcp.send(s, wire)
    read(s)
  end

  defp check(reply, status) do
    assert String.starts_with?(reply, "HTTP/1.1 #{status} ")
    [head, body] = :binary.split(reply, "\r\n\r\n")
    assert byte_size(head) + 4 <= 8192
    assert head =~ "cache-control: private, no-store"

    assert head =~
             "content-security-policy: default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"

    assert head =~ "x-content-type-options: nosniff"
    assert head =~ "connection: close"
    if status != 204, do: assert(head =~ "content-length: #{byte_size(body)}")
    [_, id] = Regex.run(~r/x-request-id: req-([0-9]+)/, head)
    {id, head, body}
  end

  test "raw target, ordered fields, unique references and typed replies", %{port: port} do
    fields = "Origin: demo\r\nCookie: a=b; c=d\r\nAccept: text/html\r\nX-Request-ID: req-0\r\n"
    {id, head, "<p>hello</p>"} = check(exchange(port, get("/a%2F/?a?b", fields)), 200)
    assert head =~ "content-type: text/html; charset=utf-8"
    assert id != "0"
    {other, _, "missing"} = check(exchange(port, get("/missing")), 404)
    assert other != id
    {_, h, "method"} = check(exchange(port, get("/f")), 405)
    assert h =~ "allow: POST"
    {_, h, ""} = check(exchange(port, get("/")), 204)
    refute h =~ "content-length"
    assert exchange(port, get("/?")) == ""
    for _ <- 1..5, do: assert_receive({:dispatch, _})
    refute_received {:dispatch, _}
  end

  test "bounded inputs and complete response validation", %{port: port} do
    padding = String.duplicate("x", 8192 - byte_size(@host) - 7)

    check(
      exchange(port, get("/?" <> String.duplicate("a", 254), "X: " <> padding <> "\r\n")),
      404
    )

    {_, _, body} = check(exchange(port, post(1024) <> String.duplicate("x", 1024)), 200)
    assert byte_size(body) == 4096

    for wire <- [get("/b"), String.replace(post(0), "/feedback", "/b")] do
      {_, head, "Request failed"} = check(exchange(port, wire), 500)
      refute head =~ "location:"
    end

    {_, _, "Request failed"} = check(exchange(port, post(1) <> "z"), 400)
    for _ <- 1..5, do: assert_receive({:dispatch, _})
    refute_received {:dispatch, _}
  end

  test "framing, method and budget rejects never enter the handler", %{port: port} do
    for {wire, status} <- [
          {get("/?" <> String.duplicate("a", 255)), 414},
          {get("/", "X: " <> String.duplicate("x", 8192 - byte_size(@host) - 6) <> "\r\n"), 431},
          {get("/", @host), 400},
          {get("/", "Cookie: a\r\ncookie: b\r\n"), 400},
          {get("/", " x: bad\r\n"), 400},
          {get("/", "Upgrade: websocket\r\n"), 400},
          {get("/", "Content-Length: 1\r\n") <> "x", 400},
          {get("/", "Transfer-Encoding: chunked\r\n"), 400},
          {post("1,2"), 400},
          {post("0\r\nContent-Length: 0"), 400},
          {post(1025), 413},
          {String.replace(post(0), @form, ""), 415},
          {String.replace(post(0), @form, @form <> "Content-Encoding: gzip\r\n"), 415},
          {String.replace(post(0), "Content-Length: 0\r\n", ""), 411},
          {String.replace(get("/"), "GET", "HEAD"), 501},
          {post(1) <> "ab", 400},
          {get("/") <> get("/"), 400}
        ] do
      check(exchange(port, wire), status)
    end

    s = connect(port)
    :ok = :gen_tcp.send(s, post(5) <> "a=")
    :ok = :gen_tcp.shutdown(s, :write)
    assert read(s) == ""
    refute_receive {:dispatch, _}, 50
  end

  defp running(port) do
    s = connect(port)
    :ok = :gen_tcp.send(s, get("/s"))
    assert_receive {:dispatch, pid}, 500
    monitor = Process.monitor(pid)
    assert Process.alive?(pid)
    {s, monitor, pid}
  end

  test "disconnect terminates the handler and releases the only slot", %{port: port} do
    {s, m, _} = running(port)
    queued = connect(port)
    :ok = :gen_tcp.send(queued, get("/"))
    refute_receive {:dispatch, _}, 60
    :ok = :gen_tcp.close(s)
    assert_receive {:DOWN, ^m, :process, _, :killed}, 500
    check(read(queued), 204)
    assert_receive {:dispatch, _}
    refute_received {:dispatch, _}
  end

  test "late input consumes the handler budget and expiry closes silently", %{port: port} do
    s = connect(port)
    :ok = :gen_tcp.send(s, "GET /s ")
    assert_receive {:admitted, _}, 500
    Process.sleep(750)
    :ok = :gen_tcp.send(s, "HTTP/1.1\r\n" <> @host <> "\r\n")
    assert_receive {:dispatch, pid}, 500
    m = Process.monitor(pid)
    refute_receive {:DOWN, ^m, _, _, _}, 800
    assert_receive {:DOWN, ^m, :process, _, :killed}, 800
    assert read(s) == ""
    check(exchange(port, get("/")), 204)
  end

  test "conflict, shutdown during work, and immediate reuse", %{
    start: start,
    port: port,
    ref: ref
  } do
    assert {:error, _} = start.(make_ref(), port, nil)
    {s, m, _} = running(port)
    :ok = Loopback.stop(ref)
    assert_receive {:DOWN, ^m, :process, _, _}, 500
    assert read(s) == ""
    assert {:ok, _} = start.(ref, port, self())
    check(exchange(port, get("/")), 204)
  end

  test "unexpected worker loss returns a redacted 500 and frees capacity", %{port: port} do
    {s, m, pid} = running(port)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^m, :process, _, _}
    {_, _, "Request failed"} = check(read(s), 500)
    check(exchange(port, get("/")), 204)
  end

  test "stop and EOF return the port", %{start: start} do
    for input <- ["stop\n", ""] do
      {:ok, io} = StringIO.open(input)
      ref = make_ref()
      assert {:ok, _} = start.(ref, 0, nil)
      {@ip, port} = :ranch.get_addr(ref)
      assert :ok = Loopback.wait(ref, io)
      assert {:error, :econnrefused} = :gen_tcp.connect(@ip, port, [], 500)
    end
  end

  test "partial form body expires before dispatch and the next request succeeds", %{port: port} do
    socket = connect(port)
    :ok = :gen_tcp.send(socket, post(5) <> "a=")
    assert_receive {:admitted, _}, 500
    assert {:error, :timeout} = :gen_tcp.recv(socket, 0, 1500)
    assert {:error, :closed} = :gen_tcp.recv(socket, 0, 1000)
    refute_received {:dispatch, _}
    check(exchange(port, get("/")), 204)
    assert_receive {:dispatch, _}
  end
end
