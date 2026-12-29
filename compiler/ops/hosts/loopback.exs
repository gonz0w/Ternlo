Code.require_file("http_fixture.exs", __DIR__)

defmodule Ternlo.Loopback do
  @moduledoc false
  @behaviour :ranch_protocol
  @behaviour :cowboy_handler
  @ip {127, 0, 0, 1}
  @budget 2000
  @max_target 256
  @max_headers 8192
  @max_head byte_size("GET  HTTP/1.1\r\n") + @max_target + @max_headers
  @media "text/plain; charset=utf-8"

  # Run in a dedicated test VM. No caller-selected code or package grants.
  def prepare do
    :ok = Application.load(:ternlo)
    {:ok, artifact} = Ternlo.compile(Ternlo.HTTPFixture.source())
    load_handler(artifact, :"probe.http")
  end

  def load_handler(artifact, module) do
    with :ok <- Ternlo.HTTPFixture.check(artifact, module),
         :non_existing <- :code.which(module),
         {:module, ^module} <- :code.load_binary(module, ~c"checked-handler", artifact.beam),
         {:ok, _} <- Application.ensure_all_started(:cowboy) do
      :ok
    else
      _ -> {:error, :contract}
    end
  end

  def start(ref, @ip, port, observer, mode) when mode in [:run, :hold, :development] do
    opts = %{
      socket_opts: [ip: @ip, port: port, send_timeout: @budget, send_timeout_close: true],
      num_acceptors: 1,
      num_conns_sups: 1,
      max_connections: 1,
      shutdown: 500
    }

    :ranch.start_listener(ref, :ranch_tcp, opts, __MODULE__, {observer, mode})
  end

  def start(_, _, _, _, _), do: {:error, :loopback_only}

  def stop(ref), do: :ranch.stop_listener(ref)

  @impl :ranch_protocol
  def start_link(ref, transport, {observer, mode}) do
    parent = self()
    deadline = System.monotonic_time(:millisecond) + @budget

    {:ok,
     spawn_link(fn ->
       {:ok, timer} = :timer.kill_after(remaining(deadline))

       try do
         {:ok, socket} = :ranch.handshake(ref)
         if observer, do: send(observer, {:admitted, self()})

         with {:ok, head} <- read_head(socket, deadline, ""),
              :ok <- preflight(head),
              :ok <- :gen_tcp.unrecv(socket, head) do
           Process.flag(:trap_exit, true)

           :cowboy_http.init(
             parent,
             ref,
             socket,
             transport,
             :undefined,
             options(observer, mode, deadline)
           )
         else
           _ -> :gen_tcp.close(socket)
         end
       after
         :timer.cancel(timer)
       end
     end)}
  end

  defp options(observer, mode, deadline) do
    %{
      protocols: [:http],
      max_keepalive: 1,
      max_header_value_length: @max_headers,
      linger_timeout: 0,
      request_timeout: remaining(deadline),
      shutdown_timeout: 100,
      middlewares: [:cowboy_handler],
      env: %{handler: __MODULE__, handler_opts: {observer, mode, deadline}}
    }
  end

  defp remaining(deadline), do: max(0, deadline - System.monotonic_time(:millisecond))

  # Cowboy normalizes headers. Bound the wire bytes first, then give Cowboy
  # the original bytes. Accept one origin-form GET without a body.
  defp read_head(socket, deadline, acc) do
    case :gen_tcp.recv(socket, 0, remaining(deadline)) do
      {:ok, bytes} when byte_size(acc) + byte_size(bytes) <= @max_head ->
        head = acc <> bytes

        case :binary.match(head, "\r\n\r\n") do
          :nomatch -> read_head(socket, deadline, head)
          {n, 4} when n + 4 == byte_size(head) -> {:ok, head}
          _ -> :reject
        end

      _ ->
        :reject
    end
  end

  defp preflight(head) do
    with ["GET " <> line, headers] when byte_size(headers) <= @max_headers <-
           :binary.split(head, "\r\n"),
         ["/" <> _ = target, "HTTP/1.1"] when byte_size(target) <= @max_target <-
           :binary.split(line, " "),
         true <- Regex.match?(~r/\A[!-~]+\z/, target),
         false <- String.contains?(target, "#"),
         :ok <- check_headers(headers) do
      :ok
    else
      _ -> :reject
    end
  end

  # Reject duplicates before Cowboy merges values. Only selected fields reach Ternlo.
  defp check_headers(headers) do
    lines = :binary.split(headers, "\r\n", [:global, :trim])

    fields =
      for line <- lines,
          [_, name, value] <- [Regex.run(~r/\A([a-zA-Z0-9-]+):([ -~]*)\z/, line)],
          into: %{},
          do: {String.downcase(name), String.trim(value)}

    if map_size(fields) == length(lines) and
         Regex.match?(~r/\A127\.0\.0\.1(:[0-9]{1,5})?\z/, Map.get(fields, "host", "")) and
         Map.get(fields, "content-length", "0") == "0" and
         not Map.has_key?(fields, "transfer-encoding") and not Map.has_key?(fields, "upgrade") do
      :ok
    else
      :reject
    end
  end

  @impl :cowboy_handler
  def init(req, {observer, mode, deadline}) do
    if remaining(deadline) == 0, do: exit(:shutdown)

    {module, selected} =
      if mode == :development,
        do: {:"web.app", ["accept"]},
        else: {:"probe.http", ["accept", "x-example"]}

    headers =
      for key <- selected,
          value = :cowboy_req.header(key, req),
          is_binary(value),
          do: {key, value}

    request =
      {:Request, :cowboy_req.method(req), :cowboy_req.path(req), :cowboy_req.qs(req), headers, ""}

    if observer, do: send(observer, {:dispatch, self()})
    if mode == :hold, do: Process.sleep(:infinity)
    result = apply(module, :handle, [request, {:deadline, deadline}])
    if remaining(deadline) == 0, do: exit(:shutdown)

    reply =
      case result do
        {:ok, {:Response, 200, @media, body}} when is_binary(body) and byte_size(body) <= 4096 ->
          :cowboy_req.reply(200, %{"content-type" => @media}, body, req)

        {:error, :InvalidRequest} ->
          :cowboy_req.reply(400, req)

        _ ->
          :cowboy_req.reply(500, req)
      end

    {:ok, reply, nil}
  end
end
