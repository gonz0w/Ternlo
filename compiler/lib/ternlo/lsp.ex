defmodule Ternlo.LSP do
  @moduledoc "JSON-RPC over stdio, full document sync with in-memory project overlays."
  alias Ternlo.{Editor, Workspace}

  def run do
    :io.setopts(:standard_io, encoding: :latin1)
    loop(%{buffers: %{}, root: nil, indexes: %{}, valid: %{}, published: %{}, shutdown: false})
  catch
    {:lsp_exit, status} -> {:exit_status, status}
  end

  defp loop(s) do
    with n when is_integer(n) and n > 0 and n <= 8_388_608 <- headers(nil, 0),
         body when is_binary(body) <- IO.binread(:stdio, n) do
      state =
        case JSON.decode(body) do
          {:ok, %{"method" => method} = request} ->
            request(s, method, request)

          _ ->
            send_error(nil, -32700, "Invalid JSON-RPC request")
            s
        end

      loop(state)
    else
      _ -> :ok
    end
  end

  defp headers(len, n) when n < 32 do
    case IO.binread(:stdio, :line) do
      line when line in ["\n", "\r\n"] ->
        len

      line when is_binary(line) ->
        case String.split(String.trim(line), ":", parts: 2) do
          [name, value] ->
            if String.downcase(name) == "content-length" do
              case Integer.parse(String.trim(value)) do
                {size, ""} -> headers(size, n + 1)
                _ -> nil
              end
            else
              headers(len, n + 1)
            end

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  defp headers(_, _), do: nil

  defp send_message(fields) do
    data = JSON.encode!(Map.put(fields, :jsonrpc, "2.0"))
    IO.binwrite(:stdio, ["Content-Length: ", to_string(byte_size(data)), "\r\n\r\n", data])
  end

  defp send_error(id, code, message),
    do: send_message(%{id: id, error: %{code: code, message: message}})

  defp request(s, method, r) do
    {value, s} = handle(method, r["params"] || %{}, s)
    if Map.has_key?(r, "id"), do: send_message(%{id: r["id"], result: value})
    s
  rescue
    e in Ternlo.FrontendError ->
      reraise e, __STACKTRACE__

    _ ->
      if r["id"], do: send_error(r["id"], -32603, "Ternlo could not process this document")
      s
  catch
    {:rpc, code, message} ->
      if r["id"], do: send_error(r["id"], code, message)
      s
  end

  defp handle("initialize", p, s) do
    caps = %{
      textDocumentSync: %{openClose: true, change: 1, save: %{includeText: true}},
      positionEncoding: "utf-16",
      hoverProvider: true,
      definitionProvider: true,
      referencesProvider: true,
      documentFormattingProvider: true,
      documentSymbolProvider: true,
      codeActionProvider: true,
      completionProvider: %{triggerCharacters: ["."]},
      renameProvider: %{prepareProvider: true},
      semanticTokensProvider: %{
        legend: %{tokenTypes: Editor.legend(), tokenModifiers: []},
        full: true
      }
    }

    root = if p["rootUri"], do: Editor.path(p["rootUri"])
    {%{serverInfo: %{name: "Ternlo"}, capabilities: caps}, %{s | root: root}}
  end

  defp handle("exit", _, s), do: throw({:lsp_exit, if(s.shutdown, do: 0, else: 1)})
  defp handle("shutdown", _, s), do: {nil, %{s | shutdown: true}}
  defp handle(_, _, %{shutdown: true}), do: throw({:rpc, -32600, "Server is shutting down"})

  defp handle(method, _, s) when method in ["initialized", "$/cancelRequest", "$/setTrace"],
    do: {nil, s}

  defp handle(method, %{"textDocument" => doc} = params, s)
       when method in ~w(textDocument/didOpen textDocument/didChange textDocument/didSave textDocument/didClose) do
    path = Editor.path(doc["uri"])
    root = Workspace.root(path, s.root || Path.dirname(path))

    buffers =
      case method do
        "textDocument/didOpen" ->
          Map.put(s.buffers, path, doc["text"])

        "textDocument/didChange" ->
          Map.put(s.buffers, path, List.last(params["contentChanges"])["text"])

        "textDocument/didSave" ->
          Map.put(s.buffers, path, params["text"] || s.buffers[path])

        "textDocument/didClose" ->
          Map.delete(s.buffers, path)
      end

    {nil, refresh(%{s | buffers: buffers}, path, root)}
  end

  defp handle("workspace/didChangeWatchedFiles", _, s) do
    {nil,
     Enum.reduce(Map.keys(s.buffers), s, fn p, acc ->
       refresh(acc, p, Workspace.root(p, s.root || Path.dirname(p)))
     end)}
  end

  # A virtual URI only names an entry in an already open, verified graph.
  defp handle("ternlo/packageSource", %{"uri" => "ternlo-pkg:" <> _ = uri}, s) do
    path = Editor.path(uri)

    source =
      Enum.find_value(s.indexes, fn {root, index} ->
        if index && Workspace.registry?(root, path) && index.sources[path] do
          case analyze(root, %{}) do
            {:ok, current} -> current.sources[path]
            _ -> nil
          end
        end
      end)

    if !source, do: throw({:rpc, -32602, "Package source unavailable. Check offline approval."})
    {source, s}
  end

  defp handle(method, %{"textDocument" => doc} = p, s) do
    path = Editor.path(doc["uri"])
    root = Workspace.root(path, s.root || Path.dirname(path))
    # Watch notifications may arrive after a request, or never arrive.
    s =
      if Workspace.packaged?(root) || s.indexes[root][:lock_digest] do
        refresh(s, path, root)
      else
        s
      end

    {Editor.feature(method, p, s), s}
  end

  defp handle(_, _, _), do: throw({:rpc, -32601, "Unsupported method"})

  defp refresh(s, path, root) do
    {index, diagnostics} =
      case analyze(root, s.buffers) do
        {:ok, i} ->
          {i, %{}}

        {:error, file, ds} ->
          previous = s.indexes[root]

          fallback =
            if previous && !previous.lock_digest && !Workspace.packaged?(root) do
              previous
            else
              case analyze(root, %{}) do
                {:ok, saved} ->
                  if previous && previous.lock_digest == saved.lock_digest,
                    do: previous,
                    else: saved

                _ ->
                  nil
              end
            end

          source = s.buffers[file] || Ternlo.CLI.source(file)
          {fallback, %{file => Enum.map(ds, &Editor.diagnostic(source, &1))}}

        :invalid ->
          {nil,
           %{
             path => [
               %{
                 severity: 1,
                 source: "ternlo",
                 code: "S9001",
                 range: Editor.range("", 0, 0),
                 message:
                   "Could not load project. Check offline package cache, lock, approval, schema and file paths."
               }
             ]
           }}
      end

    files = Enum.uniq([path | Map.keys(diagnostics) ++ Map.get(s.published, root, [])])

    for file <- files do
      send_message(%{
        method: "textDocument/publishDiagnostics",
        params: %{uri: Editor.source_uri(root, file), diagnostics: Map.get(diagnostics, file, [])}
      })
    end

    %{
      s
      | indexes: Map.put(s.indexes, root, index),
        valid: Map.put(s.valid, root, diagnostics == %{}),
        published: Map.put(s.published, root, Map.keys(diagnostics))
    }
  end

  defp analyze(root, buffers) do
    Workspace.analyze(root, buffers)
  rescue
    e in Ternlo.FrontendError -> reraise e, __STACKTRACE__
    _ -> :invalid
  end
end
