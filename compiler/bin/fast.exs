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

files = fn visit, path ->
  case File.lstat!(path).type do
    :regular ->
      [{path, :crypto.hash(:sha256, File.read!(path))}]

    :directory ->
      path |> File.ls!() |> Enum.sort() |> Enum.flat_map(&visit.(visit, Path.join(path, &1)))

    _ ->
      fail.()
  end
end

sources = fn ->
  optional = Enum.filter(~w(config include mix.lock), &(File.lstat(&1) != {:error, :enoent}))
  inputs = ~w(bin/ternlo-fast bin/fast.exs mix.exs lib src priv) ++ optional

  {File.cwd!(), System.build_info(), :erlang.system_info(:system_version),
   :erlang.system_info(:system_architecture), :compile.module_info(:md5),
   Enum.flat_map(inputs, &files.(files, &1))}
end

stamp = fn inputs ->
  target = File.read_link!(app <> "/priv")
  if Path.expand(target, app) != Path.expand("priv"), do: fail.()
  :crypto.hash(:sha256, :erlang.term_to_binary({inputs, files.(files, ebin)}))
end

load = fn ->
  verify = fn ->
    try do
      current = File.read!(receipt)
      if current != stamp.(sources.()), do: fail.()
      current
    rescue
      File.Error -> fail.()
    end
  end

  initial = verify.()
  true = Code.prepend_path(Path.expand(ebin))
  :ok = Application.load(:ternlo)
  fn -> if verify.() != initial, do: fail.() end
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
      File.write!(receipt, stamp.(before))

    [_, "build" | _] = args ->
      load.()
      apply(Ternlo.Tool, :main, [args])

    [cwd, mode, "--out", out, project]
    when mode in ["session", "worker-session"] and out != "" and project != "" ->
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
        "usage: ternlo-fast prepare | build [OPTIONS] PROJECT | session|worker-session --out DIR PROJECT"
      )

      throw(:invalid_preparation)
  end
catch
  :invalid_preparation -> System.halt(1)
  :session_failed -> System.halt(1)
end
