# Treat the compiler checkout and its build directory as trusted. Check
# freshness before putting local output on the code path. Keep the script
# at top level so a build does not compile a new launcher module.
root = "_build/fast"
app = root <> "/lib/ternlo"
ebin = app <> "/ebin"
receipt = root <> "/ready"

fail = fn ->
  IO.puts(
    :stderr,
    "Missing or stale compiler. Run bin/ternlo-fast prepare in a trusted checkout."
  )

  throw(:invalid_preparation)
end

regular = fn path ->
  case :file.read_file(path, [:raw]) do
    {:ok, bytes} -> bytes
    _ -> fail.()
  end
end

files = fn visit, path ->
  case File.lstat!(path, [:raw, time: :posix]).type do
    :regular ->
      [{path, :regular, :crypto.hash(:sha256, regular.(path))}]

    :directory ->
      names = File.ls!(path) |> Enum.sort()
      [{path, :directory, names} | Enum.flat_map(names, &visit.(visit, Path.join(path, &1)))]

    _ ->
      fail.()
  end
end

identity = fn ->
  optional =
    Enum.filter(~w(config include mix.lock), &(File.lstat(&1, [:raw]) != {:error, :enoent}))

  {File.cwd!(), System.build_info(), :erlang.system_info(:system_version),
   :erlang.system_info(:system_architecture), :compile.module_info(:md5), optional}
end

sources = fn ->
  id = identity.()
  inputs = ~w(bin/ternlo-fast bin/fast.exs mix.exs lib src priv) ++ elem(id, 5)
  {id, Enum.flat_map(inputs, &files.(files, &1))}
end

link = fn ->
  target = File.read_link!(app <> "/priv")
  if Path.expand(target, app) != Path.expand("priv"), do: fail.()
  target
end

stamp = fn inputs, target, outputs ->
  :crypto.hash(:sha256, :erlang.term_to_binary({inputs, target, outputs}))
end

read_receipt = fn ->
  if File.lstat!(receipt, [:raw]).type != :regular, do: fail.()
  regular.(receipt)
end

load = fn ->
  try do
    initial = read_receipt.()
    {id, entries} = inputs = sources.()
    target = link.()
    outputs = files.(files, ebin)
    if initial != stamp.(inputs, target, outputs), do: fail.()

    true = Code.prepend_path(Path.expand(ebin))
    :ok = Application.load(:ternlo)
    check = apply(Ternlo.Freshness, :verifier, [entries ++ outputs])

    fn ->
      try do
        unless read_receipt.() == initial and identity.() == id and link.() == target and check.(),
          do: fail.()
      rescue
        File.Error -> fail.()
      end
    end
  rescue
    File.Error -> fail.()
  end
end

try do
  case System.argv() do
    [_, "prepare"] ->
      before = sources.()

      {log, status} =
        System.cmd("mix", ["compile", "--force", "--warnings-as-errors"],
          env: [{"MIX_BUILD_PATH", Path.expand(root)}],
          stderr_to_stdout: true
        )

      IO.write(:stderr, log)
      if status != 0, do: System.halt(status)
      if sources.() != before, do: fail.()

      case File.lstat(receipt) do
        {:ok, %{type: :regular}} -> :ok
        {:error, :enoent} -> :ok
        _ -> fail.()
      end

      File.write!(receipt, stamp.(before, link.(), files.(files, ebin)))

    [cwd, "mcp", project] when project != "" ->
      apply(Ternlo.MCP, :run, [Path.expand(project, cwd), load.()])

    [_, "build" | _] = args ->
      load.()
      apply(Ternlo.Tool, :main, [args])

    [cwd, mode, "--out", out, project]
    when mode in ["session", "worker-session", "snapshot-session"] and out != "" and project != "" ->
      verify = load.()

      apply(Ternlo.BuildSession, :run, [
        Path.absname(project, cwd),
        Path.absname(out, cwd),
        verify,
        mode
      ])

    _ ->
      IO.puts(
        :stderr,
        "usage: ternlo-fast prepare | mcp PROJECT | build [OPTIONS] PROJECT | session|worker-session|snapshot-session --out DIR PROJECT"
      )

      throw(:invalid_preparation)
  end
catch
  :invalid_preparation -> System.halt(1)
  :session_failed -> System.halt(1)
end
