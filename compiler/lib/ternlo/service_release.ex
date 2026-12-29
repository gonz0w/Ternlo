defmodule Ternlo.ServiceRelease do
  @moduledoc "Package the v1 readings or typed web application with a host-specific OTP runtime."

  # Each query corresponds to a fixed parameter and result codec in ternlo_pg.
  @sql %{
    "check.sql" => "527e3e6f409d7922d400f9fc750fabd1fab6a4a356ebb89930147c4bbc517621",
    "get.sql" => "d996c288147556ad12f351ef27cc32774ad1562dac13775b50471fc77fc0aabc",
    "insert.sql" => "148b8f89391fc6d56102d83b1b1bdf0275c87d1469bb0b7a8fe4f31895edab94",
    "latest.sql" => "afd83a88718f5c544459e81c0403beb4750a108214d6b3b0b2bd66f67bfd752a",
    "schema.json" => "54d3c7c4c63e52990df9f942a86eb9713acc1878df29f2997f1ac239231b9568",
    "schema.sql" => "922a59e447a0ef897e83c5cef92fcaea4732032461276efde71321bb19dd90b3"
  }
  @abi %{
    "boot" => {~w(SupervisorGrant), "Result<ServiceTree, CallError>", false},
    "put" => {~w(ReadingRepo Int Bytes Deadline), "Result<Int, ServiceError>", false},
    "get" => {~w(ReadingRepo Int Deadline), "Result<Option<Int>, ServiceError>", false},
    "alert" => {~w(Int), "Bool", true},
    "remote_put" => {~w(RemoteReadings Int Int Deadline), "Result<Int, ServiceError>", false},
    "remote_get" => {~w(RemoteReadings Int Deadline), "Result<Option<Int>, ServiceError>", false}
  }

  def sql(dir) do
    unless Enum.sort(File.ls!(dir)) == Enum.sort(Map.keys(@sql)),
      do: Mix.raise("S7001 unknown or missing SQL file")

    for {file, expected} <- @sql, into: %{} do
      data = File.read!(Path.join(dir, file))

      if hash(data) != expected,
        do: Mix.raise("S7001 unsupported v1 SQL or schema drift in #{file}")

      {"sql/" <> file, data}
    end
  end

  defp hash(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  defp files(root) do
    if File.regular?(Path.join(root, "web.json")) do
      plan = Ternlo.SQL.load(root)
      app = Ternlo.Artifacts.files(root, plan["queries"]) |> Map.merge(Ternlo.VM.web_files())
      meta = :json.decode(app["web.app.ternlo.json"] || Mix.raise("S9002 missing web.app"))

      unless Enum.any?(meta["exports"], fn f ->
               f["name"] == "routes" and f["pure"] and f["parameters"] == [] and
                 f["returns"] ==
                   "List<(String, String, String, fn(Database, Map<String, Int>, Json, Deadline) -> Result<(Int, Json), ServiceError>)>"
             end),
             do: Mix.raise("S9002 invalid web.app.routes signature")

      migrations =
        for path <- Path.wildcard(Path.join(root, "sql/migrations/*.sql")),
            into: %{},
            do: {"sql/migrations/" <> Path.basename(path), File.read!(path)}

      extra = %{
        "sql/plan.json" => Ternlo.Metadata.encode(plan),
        "web.json" => File.read!(Path.join(root, "web.json"))
      }

      host =
        if Map.has_key?(app, "ternlo_mesh.beam") do
          unless app["packages.lock"] && app["web.shard.ternlo.json"],
            do: Mix.raise("S1301 cluster release requires a locked web.shard protocol")

          shard = :json.decode(app["web.shard.ternlo.json"])

          exports =
            for f <- shard["exports"],
                into: %{},
                do: {f["name"], {Enum.map(f["parameters"], & &1["type"]), f["returns"]}}

          protocol =
            Enum.any?(shard["types"], fn
              %{
                "name" => "Classifier",
                "messages" => [
                  %{
                    "mode" => "ask",
                    "name" => "Classify",
                    "params" => ["Int", "Int", "Int"],
                    "reply" => "Bool"
                  }
                ]
              } ->
                true

              _ ->
                false
            end)

          unless protocol and
                   exports["boot"] == {["SupervisorGrant"], "Result<ShardTree, CallError>"} and
                   exports["classify"] ==
                     {~w(ShardTree Int Int Int Deadline), "Result<Bool, CallError>"},
                 do: Mix.raise("S1301 incompatible web.shard v1 interface")

          "ternlo_mesh"
        else
          "ternlo_web"
        end

      bundle(app, Map.merge(extra, migrations), host)
    else
      readings(root)
    end
  end

  defp readings(root) do
    app = Ternlo.Artifacts.files(Path.join(root, "src"))
    meta = :json.decode(Map.fetch!(app, "service.readings.ternlo.json"))

    abi =
      for f <- meta["exports"],
          into: %{},
          do: {f["name"], {Enum.map(f["parameters"], & &1["type"]), f["returns"], f["pure"]}}

    if abi != @abi, do: Mix.raise("S7002 incompatible readings ABI")
    bundle(app, sql(Path.join(root, "sql")), "ternlo_service")
  end

  defp bundle(app, extra, host) do
    otp = to_string(:code.root_dir())
    erts = "erts-#{:erlang.system_info(:version)}/bin"

    libs =
      for name <- ~w(kernel stdlib crypto asn1 public_key ssl)a,
          [dir] = Path.wildcard(Path.join([otp, "lib", "#{name}-*"])),
          sub <- ~w(ebin priv),
          file <- Path.wildcard(Path.join([dir, sub, "**", "*"])),
          File.regular?(file),
          into: %{} do
        {Path.join(["lib", Path.basename(dir), Path.relative_to(file, dir)]), File.read!(file)}
      end

    bins =
      for file <- ~w(erlexec beam.smp erl_child_setup inet_gethost),
          into: %{},
          do: {erts <> "/" <> file, File.read!(Path.join([otp, erts, file]))}

    files =
      Map.new(app, fn {name, data} -> {"ebin/" <> name, data} end)
      |> Map.merge(extra)
      |> Map.merge(libs)
      |> Map.merge(bins)
      |> Map.put("bin/no_dot_erlang.boot", File.read!(Path.join(otp, "bin/no_dot_erlang.boot")))
      |> Map.put("bin/service", """
      #!/bin/sh
      set -eu
      root=$(cd "$(dirname "$0")/.." && pwd -P)
      cd "$root"
      unset ERL_FLAGS ERL_AFLAGS ERL_ZFLAGS ERL_LIBS ERL_PATH
      export ROOTDIR="$root" BINDIR="$root/#{erts}" EMU=beam PROGNAME=erl ERL_CRASH_DUMP=/dev/null
      exec "$BINDIR/erlexec" +S 4:4 -boot "$root/bin/no_dot_erlang" -noshell -noinput -pa "$root/ebin" -eval '#{host}:start().' -extra "$@"
      """)

    inventory =
      files |> Enum.sort() |> Enum.map_join(fn {path, data} -> "#{hash(data)}  #{path}\n" end)

    Map.put(files, "SHA256SUMS", inventory)
  end

  defp mode("bin/service"), do: 0o755
  defp mode("erts-" <> _), do: 0o755
  defp mode(_), do: 0o644

  def build(root, out) do
    files = files(root)
    File.mkdir_p!(Path.dirname(out))
    File.mkdir!(out)

    for {name, data} <- files do
      path = Path.join(out, name)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, data, [:exclusive])
      File.chmod!(path, mode(name))
    end

    check(out, files)
  end

  def verify(root, out), do: check(out, files(root))

  defp check(out, files) do
    visit(out, Map.to_list(files), out)
    hash(files["SHA256SUMS"])
  end

  defp visit(dir, files, out) do
    children = Enum.group_by(files, fn {name, _} -> hd(Path.split(name)) end)

    unless File.lstat!(dir).type == :directory and
             Enum.sort(File.ls!(dir)) == Enum.sort(Map.keys(children)),
           do: Mix.raise("S7003 unexpected release contents at #{dir}")

    for {name, entries} <- children do
      path = Path.join(dir, name)

      case entries do
        [{^name, data}] ->
          stat = File.lstat!(path)

          unless stat.type == :regular and stat.size == byte_size(data) and
                   Bitwise.band(stat.mode, 0o7777) == mode(Path.relative_to(path, out)) and
                   File.read!(path) == data,
                 do: Mix.raise("S7003 release mismatch at #{path}")

        _ ->
          visit(path, Enum.map(entries, fn {p, b} -> {Path.relative_to(p, name), b} end), out)
      end
    end
  end
end
