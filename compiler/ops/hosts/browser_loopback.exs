Code.require_file("browser_contract.exs", __DIR__)
Code.require_file("feedback.exs", __DIR__)

defmodule Ternlo.BrowserLoopback do
  @moduledoc "Single-request browser and synthetic feedback trials in disposable VMs."
  alias Ternlo.Feedback
  @behaviour :ranch_protocol
  @behaviour :cowboy_stream
  @ip {127, 0, 0, 1}
  @budget 2000

  def prepare(root, selection) do
    with {:ok, run} <- Ternlo.BrowserContract.load(root, selection),
         {:ok, _} <- Application.ensure_all_started(:cowboy) do
      {:ok, fn ref, port, observer -> listen(ref, port, run, observer) end}
    end
  end

  def start_feedback(ref, port, gate, observer, mode) do
    with board when is_pid(board) <- Feedback.owner(gate),
         {:ok, _} <- Application.ensure_all_started(:cowboy),
         {:ok, listener} <- listen(ref, port, {:feedback, gate, mode}, observer) do
      # A closed gate alone would leave the TCP port accepting connections.
      # Never replace a lost board with an empty ledger.
      spawn(fn ->
        for pid <- [board, gate, listener], do: Process.monitor(pid)

        receive do
          {:DOWN, _, :process, ^listener, _} -> :ok
          {:DOWN, _, :process, _, _} -> if Process.alive?(listener), do: stop(ref)
        end
      end)

      {:ok, listener}
    else
      nil -> {:error, :closed}
      error -> error
    end
  end

  defp listen(ref, port, run, observer) do
    opts = %{
      socket_opts: [ip: @ip, port: port, send_timeout: @budget, send_timeout_close: true],
      num_acceptors: 1,
      num_conns_sups: 1,
      max_connections: 1,
      shutdown: 500
    }

    :ranch.start_listener(ref, :ranch_tcp, opts, __MODULE__, {run, observer})
  end

  def stop(ref), do: :ranch.stop_listener(ref)

  def wait(ref, io) do
    try do
      read_control(io)
    after
      stop(ref)
    end
  end

  defp read_control(io) do
    case IO.read(io, :line) do
      :eof -> :ok
      {:error, _} = error -> error
      line -> if String.trim(line) == "stop", do: :ok, else: read_control(io)
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
  defp left(state), do: max(0, state.until - now())

  @impl :ranch_protocol
  def start_link(ref, transport, {run, observer}) do
    parent = self()

    state = %{
      until: now() + @budget,
      run: run,
      observer: observer,
      serial: System.unique_integer([:monotonic, :positive])
    }

    {:ok,
     spawn_link(fn ->
       {:ok, timer} = :timer.kill_after(left(state))

       try do
         {:ok, socket} = :ranch.handshake(ref)
         state = admit(state)
         if observer, do: send(observer, {:admitted, self()})

         case preflight(socket, state) do
           {:ok, wire, request, headers} ->
             :ok = :gen_tcp.unrecv(socket, wire)
             Process.flag(:trap_exit, true)

             opts = %{
               protocols: [:http],
               max_keepalive: 1,
               linger_timeout: 0,
               max_header_value_length: 8192,
               max_header_name_length: 8192,
               max_headers: 2048,
               request_timeout: left(state),
               stream_handlers: [__MODULE__],
               browser: Map.merge(state, %{request: request, headers: headers, socket: socket})
             }

             :cowboy_http.init(parent, ref, socket, transport, :undefined, opts)

           {:error, status} ->
             if left(state) > 0 do
               {:response, code, headers, body} =
                 response(status, [], {:Plain, "Request failed"}, state)

               :gen_tcp.send(socket, [
                 :cow_http.response(code, :"HTTP/1.1", Map.to_list(headers)),
                 body
               ])
             end

             :gen_tcp.close(socket)

           :closed ->
             :gen_tcp.close(socket)
         end
       after
         :timer.cancel(timer)
       end
     end)}
  end

  defp admit(%{run: {:feedback, gate, mode}} = state) do
    case Feedback.reserve(gate, state.serial, state.until, mode) do
      {:ok, id} -> Map.put(state, :admission, id)
      {:error, _} -> exit(:normal)
    end
  end

  defp admit(state), do: state

  # Read bounded lines, then exactly the declared bytes from the same TCP
  # buffer. Replay the entire original message once to Cowboy.
  defp line(socket, state, limit, status) do
    if limit < 2, do: throw(status)
    :ok = :inet.setopts(socket, packet: :line, packet_size: limit)

    case :gen_tcp.recv(socket, 0, left(state)) do
      {:ok, bytes} when byte_size(bytes) <= limit ->
        if !String.ends_with?(bytes, "\r\n"),
          do: throw(if(byte_size(bytes) == limit, do: status, else: 400))

        bytes

      {:error, :emsgsize} ->
        throw(status)

      _ ->
        throw(:closed)
    end
  end

  defp fields(socket, state, remaining, acc) do
    raw = line(socket, state, remaining, 431)

    if raw == "\r\n" do
      Enum.reverse(acc)
    else
      case Regex.run(~r/\A([a-zA-Z0-9!#$%&'*+.^_|~-]+): *([^\x00-\x1f\x7f]*?) *\r\n\z/, raw) do
        [_, key, value] ->
          fields(socket, state, remaining - byte_size(raw), [
            {String.downcase(key, :ascii), value, raw} | acc
          ])

        _ ->
          throw(400)
      end
    end
  end

  defp preflight(socket, state) do
    first = line(socket, state, 320, 414)

    [method, target] =
      case Regex.run(~r/\A([a-zA-Z0-9!#$%&'*+.^_|~-]+) (\/[!-~]*) HTTP\/1\.1\r\n\z/, first) do
        [_, m, t] -> [m, t]
        _ -> throw(400)
      end

    if byte_size(target) > 256, do: throw(414)
    if String.contains?(target, "#"), do: throw(400)
    [path | query] = :binary.split(target, "?")
    rows = fields(socket, state, 8192, [])
    headers = Map.new(rows, fn {k, v, _} -> {k, v} end)
    {:ok, port} = :inet.port(socket)

    if map_size(headers) != length(rows) or
         headers["host"] not in ["127.0.0.1", "127.0.0.1:#{port}"] or
         Enum.any?(
           ~w(upgrade transfer-encoding expect http2-settings trailer),
           &Map.has_key?(headers, &1)
         ) or
         headers["connection"] not in [nil, "close", "keep-alive"],
       do: throw(400)

    declared =
      case headers["content-length"] do
        nil ->
          nil

        n ->
          unless Regex.match?(~r/\A(?:0|[1-9][0-9]*)\z/, n), do: throw(400)
          if byte_size(n) > 4 or String.to_integer(n) > 1024, do: throw(413)
          String.to_integer(n)
      end

    if method not in ["GET", "POST"], do: throw(501)
    if method == "GET" and declared not in [nil, 0], do: throw(400)
    if method == "POST" and is_nil(declared), do: throw(411)

    if headers["content-encoding"] ||
         (method == "POST" and
            !Regex.match?(
              ~r/\Aapplication\/x-www-form-urlencoded(?: *; *charset=utf-8)?\z/i,
              headers["content-type"] || ""
            )),
       do: throw(415)

    :ok = :inet.setopts(socket, packet: :raw, packet_size: 0)

    body =
      case declared do
        n when n in [nil, 0] ->
          ""

        n ->
          case :gen_tcp.recv(socket, n, left(state)) do
            {:ok, b} when byte_size(b) == n -> b
            _ -> throw(:closed)
          end
      end

    case :gen_tcp.recv(socket, 1, 0) do
      {:error, :timeout} -> :ok
      {:ok, _} -> throw(400)
      _ -> throw(:closed)
    end

    raw = IO.iodata_to_binary([Enum.map(rows, &elem(&1, 2)), "\r\n"])
    selected = for {k, v, _} <- rows, k in ~w(accept content-type cookie origin), do: {k, v}

    request = %{
      method: method,
      path: path,
      query: List.first(query),
      body: body,
      declared: declared,
      selected: selected,
      header_bytes: byte_size(raw),
      serial: state.serial
    }

    {:ok, first <> raw <> body, request, headers}
  catch
    :closed -> :closed
    code when is_integer(code) -> {:error, code}
  end

  @impl :cowboy_stream
  def init(id, req, %{browser: state}) do
    r = state.request

    cond do
      id != 1 or req.method != r.method or req.path != r.path or req.qs != (r.query || "") or
        req.headers != state.headers or req.body_length != byte_size(r.body) ->
        finish({:error, :input}, state)

      req.has_body ->
        {[{:flow, byte_size(r.body)}], Map.put(state, :received, "")}

      true ->
        dispatch(id, state)
    end
  end

  @impl :cowboy_stream
  def data(id, fin, bytes, state) do
    body = state.received <> bytes

    cond do
      fin == :fin and body == state.request.body ->
        dispatch(id, state)

      fin == :nofin and byte_size(body) < byte_size(state.request.body) ->
        {[], %{state | received: body}}

      true ->
        finish({:error, :input}, state)
    end
  end

  defp dispatch(1, %{run: {:feedback, gate, _}, admission: id} = state) do
    case Feedback.dispatch(gate, id, state.request) do
      :ok -> {[], state}
      {:error, _} -> finish(:no_reply, state)
    end
  end

  defp dispatch(id, state) do
    owner = self()

    pid =
      spawn_link(fn ->
        result =
          try do
            state.run.(
              Map.put(state.request, :remaining_ms, left(state)),
              state.until,
              state.observer
            )
          catch
            _, _ -> {:error, :handler}
          end

        send(owner, {{owner, id}, {:done, self(), result}})
      end)

    {[{:spawn, pid, 100}], Map.put(state, :worker, pid)}
  end

  @impl :cowboy_stream
  def info(1, {:feedback, id, result}, %{admission: id} = state) do
    reply =
      case result do
        :saved -> {:ok, 303, [{:Location, "/greeting"}], :Empty}
        :silent -> :no_reply
        {:ok, _, _, _} = typed -> typed
        {code, message} when code >= 400 -> {:ok, code, [], {:Plain, message}}
      end

    finish(reply, state)
  end

  def info(_, {:done, pid, result}, %{worker: pid} = state), do: finish(result, state)
  def info(_, {:EXIT, pid, _}, %{worker: pid} = state), do: finish({:error, :handler}, state)
  def info(_, _, state), do: {[], state}

  @impl :cowboy_stream
  def terminate(_, _, %{worker: pid}) do
    monitor = Process.monitor(pid)
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^monitor, :process, ^pid, _} -> :ok
    end
  end

  def terminate(_, _, %{admission: id, run: {:feedback, gate, _}}) do
    Feedback.cancel(gate, id)
  end

  def terminate(_, _, _), do: :ok

  @impl :cowboy_stream
  def early_error(_, _, _, _, %{browser: state}),
    do: response(400, [], {:Plain, "Request failed"}, state)

  defp finish(result, state) do
    if result == :no_reply or left(state) == 0 do
      :gen_tcp.close(state.socket)
      {[:stop], state}
    else
      command =
        case result do
          {:ok, status, fields, entity} ->
            response(status, fields, entity, state)

          {:error, reason} ->
            code = if reason in [:input, :invalid_request], do: 400, else: 500
            response(code, [], {:Plain, "Request failed"}, state)
        end

      {[command, :stop], state}
    end
  end

  defp response(code, fields, entity, state) do
    headers = %{
      "connection" => "close",
      "x-request-id" => "req-#{state.serial}",
      "cache-control" => "private, no-store",
      "x-content-type-options" => "nosniff",
      "content-security-policy" =>
        "default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"
    }

    headers =
      Enum.reduce(fields, headers, fn
        {:Location, path}, h -> Map.put(h, "location", path)
        :AllowGet, h -> Map.put(h, "allow", "GET")
        :AllowPost, h -> Map.put(h, "allow", "POST")
        _, h -> h
      end)

    {headers, body} =
      case entity do
        :Empty ->
          {headers, ""}

        {media, text} ->
          type = if media == :Html, do: "text/html", else: "text/plain"
          {Map.put(headers, "content-type", type <> "; charset=utf-8"), text}
      end

    headers =
      if code == 204,
        do: headers,
        else: Map.put(headers, "content-length", Integer.to_string(byte_size(body)))

    wire = :cow_http.response(code, :"HTTP/1.1", Map.to_list(headers))

    if IO.iodata_length(wire) > 8192 or byte_size(body) > 4096 do
      response(500, [], {:Plain, "Request failed"}, state)
    else
      {:response, code, headers, body}
    end
  end
end
