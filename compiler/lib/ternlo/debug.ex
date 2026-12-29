defmodule Ternlo.Debug do
  @moduledoc "Local Debug Adapter Protocol for first-party tests. Instrument only explicit entry lines."
  @runner """
  lists:foreach(fun({M,F})->unit=apply(Atom(M),Atom(F),[]) end,Input),halt(0).
  """
  def run(root) do
    :io.setopts(:standard_io, encoding: :latin1)
    configure(root, %{})
  end

  defp write(obj) do
    bytes = JSON.encode!(Map.put(obj, :seq, System.unique_integer([:positive, :monotonic])))

    IO.binwrite(:stdio, [
      "Content-Length: ",
      Integer.to_string(byte_size(bytes)),
      "\r\n\r\n",
      bytes
    ])
  end

  defp event(name, body), do: write(%{type: "event", event: name, body: body})

  defp reply(req, body \\ %{}, ok \\ true),
    do:
      write(%{
        type: "response",
        success: ok,
        command: req["command"],
        request_seq: req["seq"],
        body: body
      })

  defp read do
    with "Content-Length: " <> size <- IO.binread(:stdio, :line),
         {n, ""} when n in 1..1_048_576 <- Integer.parse(String.trim(size)),
         blank when blank in ["\n", "\r\n"] <- IO.binread(:stdio, :line),
         packet when is_binary(packet) <- IO.binread(:stdio, n),
         {:ok, %{"command" => _} = req} <- JSON.decode(packet) do
      req
    else
      _ -> %{"command" => "disconnect"}
    end
  end

  defp configure(root, breaks) do
    req = read()

    case req["command"] do
      "initialize" ->
        reply(req, %{supportsConfigurationDoneRequest: true})
        event("initialized", %{})
        configure(root, breaks)

      "launch" ->
        reply(req)
        configure(root, breaks)

      "setBreakpoints" ->
        path = Path.expand(req["arguments"]["source"]["path"])
        lines = Enum.map(req["arguments"]["breakpoints"] || [], & &1["line"])

        available =
          for entry <- Ternlo.CLI.check(root),
              Path.expand(entry.path) == path,
              %{kind: :function, fields: f} <- entry.checked.tree.fields.items,
              do: f.name.line

        reply(req, %{breakpoints: Enum.map(lines, &%{verified: &1 in available, line: &1})})
        configure(root, Map.put(breaks, path, lines))

      "configurationDone" ->
        reply(req)
        artifacts = Ternlo.CLI.compile(root, {:debug, breaks})
        tests = for a <- artifacts, t <- a.manifest.tests, do: {a.name, t}
        Ternlo.VM.execute(artifacts, tests, @runner, &launch/3)

      "disconnect" ->
        reply(req)

      _ ->
        reply(req, %{}, false)
        configure(root, breaks)
    end
  end

  defp launch(dir, env, code) do
    unset = for {key, nil} <- env, do: {String.to_charlist(key), false}

    port =
      Port.open({:spawn_executable, System.find_executable("erl")}, [
        :binary,
        :exit_status,
        {:cd, dir},
        {:env, unset},
        {:line, 1_048_576},
        {:args, ["+S", "2:2", "-boot", "start_clean", "-noshell", "-eval", code]}
      ])

    try do
      wait(port)
    after
      if Port.info(port), do: Port.close(port)
      event("terminated", %{})
    end
  end

  defp wait(port) do
    receive do
      {^port, {:data, {:eol, line}}} ->
        case JSON.decode(line) do
          {:ok, %{"values" => _} = frame} ->
            event("stopped", %{reason: "breakpoint", threadId: 1, allThreadsStopped: true})
            paused(port, frame)

          _ ->
            wait(port)
        end

      {^port, {:exit_status, code}} ->
        event("exited", %{exitCode: code})
    after
      10000 -> event("output", %{output: "Ternlo test timed out\n"})
    end
  end

  defp paused(port, f) do
    req = read()

    case req["command"] do
      "next" ->
        reply(req)
        Port.command(port, "next\n")
        wait(port)

      "continue" ->
        reply(req, %{allThreadsContinued: true})
        Port.command(port, "go\n")
        wait(port)

      "disconnect" ->
        reply(req)

      cmd ->
        body =
          case cmd do
            "threads" ->
              %{threads: [%{id: 1, name: "Ternlo tests"}]}

            "stackTrace" ->
              %{
                stackFrames: [
                  %{
                    id: 1,
                    name: f["name"],
                    line: f["line"],
                    column: 1,
                    source: %{path: f["path"]}
                  }
                ]
              }

            "scopes" ->
              %{
                scopes: [
                  %{name: "Scalar arguments and locals", variablesReference: 1, expensive: false}
                ]
              }

            "variables" ->
              %{variables: f["values"]}

            _ ->
              nil
          end

        reply(req, body || %{}, not is_nil(body))
        paused(port, f)
    end
  end
end
