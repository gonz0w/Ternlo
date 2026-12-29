Code.require_file("loopback.exs", __DIR__)
ExUnit.start()

defmodule LoopbackTest do
  use ExUnit.Case
  alias Ternlo.Loopback

  @ip {127, 0, 0, 1}
  @target "/articles/orchard-notes/?q=a%20b"
  @headers "Host: 127.0.0.1\r\nAccept: text/plain\r\nX-Example: two\r\n"

  setup_all do
    :ok = Loopback.prepare()
  end

  defp listen(mode \\ :run, port \\ 0) do
    ref = make_ref()
    {:ok, _} = Loopback.start(ref, @ip, port, self(), mode)
    on_exit(fn -> Loopback.stop(ref) end)
    assert {@ip, bound} = :ranch.get_addr(ref)
    {ref, bound}
  end

  defp connect(port) do
    {:ok, socket} = :gen_tcp.connect(@ip, port, [:binary, active: false], 1000)
    socket
  end

  defp get(target \\ @target, headers \\ @headers),
    do: "GET #{target} HTTP/1.1\r\n#{headers}\r\n"

  defp exchange(port, request) do
    socket = connect(port)
    :ok = :gen_tcp.send(socket, request)
    result = read(socket, "")
    :gen_tcp.close(socket)
    result
  end

  defp read(socket, data) do
    case :gen_tcp.recv(socket, 0, 3000) do
      {:ok, bytes} -> read(socket, data <> bytes)
      {:error, :closed} -> data
    end
  end

  test "one checked GET preserves the target and selected headers" do
    {_, port} = listen()
    [head, "hello"] = String.split(exchange(port, get()), "\r\n\r\n")
    assert byte_size(head) + 4 <= 8192
    assert head =~ "HTTP/1.1 200 "
    assert head =~ "content-type: text/plain; charset=utf-8"
    assert head =~ "content-length: 5"
    assert_receive {:dispatch, _}

    for req <- [
          get("/articles/%6Frchard-notes/?q=a%20b"),
          get("/articles/orchard-notes/?q=a+b"),
          get("/articles/orchard-notes?q=a%20b"),
          get(@target, String.replace(@headers, "two", "one"))
        ] do
      assert exchange(port, req) =~ "HTTP/1.1 400 "
      assert_receive {:dispatch, _}
    end
  end

  test "admit exact byte limits but reject one extra byte before dispatch" do
    {_, port} = listen()
    target = "/" <> String.duplicate("x", 255)
    padding = String.duplicate("p", 8192 - byte_size(@headers) - 2)
    headers = String.replace(@headers, "two", "two" <> padding)
    assert byte_size(headers <> "\r\n") == 8192
    assert exchange(port, get(target, headers)) =~ "HTTP/1.1 400 "
    assert_receive {:dispatch, _}
    assert exchange(port, get(target <> "x")) == ""
    assert exchange(port, get(@target, String.replace(headers, "two", "twoX"))) == ""
    refute_received {:dispatch, _}
  end

  test "unsupported requests never dispatch" do
    {_, port} = listen()

    for req <- [
          String.replace(get(), "GET ", "POST "),
          get(@target <> "#fragment"),
          get(@target <> "\t"),
          get(@target, @headers <> "Content-Length: 1\r\n") <> "x",
          get(@target, @headers <> "Transfer-Encoding: chunked\r\n"),
          get(@target, @headers <> "Accept: text/plain\r\n")
        ] do
      assert exchange(port, req) == ""
    end

    refute_received {:dispatch, _}
  end

  test "refuse other bind addresses and occupied ports, then release the port" do
    assert {:error, :loopback_only} = Loopback.start(make_ref(), {0, 0, 0, 0}, 0, self(), :run)
    {ref, port} = listen()
    assert {:error, :eaddrinuse} = Loopback.start(make_ref(), @ip, port, self(), :run)
    :ok = Loopback.stop(ref)
    {_, ^port} = listen(:run, port)
    assert exchange(port, get()) =~ "200 OK"
  end

  test "a partial request spends the same two seconds as its worker" do
    {_, port} = listen(:hold)
    socket = connect(port)
    :ok = :gen_tcp.send(socket, "GET ")
    assert_receive {:admitted, _}, 1000
    start = System.monotonic_time(:millisecond)
    Process.sleep(750)
    :ok = :gen_tcp.send(socket, String.replace_prefix(get(), "GET ", ""))
    assert_receive {:dispatch, worker}, 500
    monitor = Process.monitor(worker)
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}, 1650
    assert (System.monotonic_time(:millisecond) - start) in 1750..2400
    assert {:error, :closed} = :gen_tcp.recv(socket, 0, 500)
  end

  test "disconnect releases the only slot and shutdown stops in-flight work" do
    {ref, port} = listen(:hold)
    first = connect(port)
    :ok = :gen_tcp.send(first, get())
    assert_receive {:dispatch, worker}, 1000
    monitor = Process.monitor(worker)
    second = connect(port)
    :ok = :gen_tcp.send(second, get())
    refute_receive {:dispatch, _}, 100
    :gen_tcp.close(first)
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}, 750
    assert_receive {:dispatch, next}, 750
    monitor = Process.monitor(next)
    :ok = Loopback.stop(ref)
    assert_receive {:DOWN, ^monitor, :process, ^next, _}, 750
    assert {:error, :closed} = :gen_tcp.recv(second, 0, 500)
    {_, ^port} = listen(:run, port)
  end
end
