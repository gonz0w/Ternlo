defmodule Ternlo.Packages do
  @moduledoc """
  Offline, exact-version package graph. Only data files and a checked subset
  of Ternlo expressions enter resolution. No dependency produces host BEAM.
  """
  alias Ternlo.Checker.Imports
  @version ~r/^(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)$/
  @name ~r/^[a-z][a-z0-9_]{0,47}$/
  @dependency ~r/^([a-z][a-z0-9_]{0,47})\s*=\s*\{\s*version\s*=\s*"([^"]+)"\s*,\s*source\s*=\s*"([^"]+)"\s*,\s*mode\s*=\s*"isolated"\s*\}$/
  @binding "TLW1:Int64->Int64"
  def digest(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

  def lock(root) do
    plan = resolve(root)
    file = Path.join(root, "project.lock")

    if match?({:ok, %{type: t}} when t != :regular, File.lstat(file)),
      do: reject("invalid lock destination")

    tmp = file <> "." <> Base.url_encode64(:crypto.strong_rand_bytes(12))
    File.write!(tmp, plan.lock, [:exclusive])
    File.rename!(tmp, file)
    plan.digest
  end

  def verify(root) do
    lock = read(root, "project.lock", 65536)
    plan = resolve(root)
    if lock != plan.lock, do: reject("lock drift in metadata, graph or worker artifact")
    plan
  end

  defp resolve(root) do
    app = manifest(root)
    nodes = Enum.reduce(app.deps, %{}, &visit(&1, root, [], &2))
    if Map.has_key?(nodes, app.name), do: reject("package conflicts with host")
    sources = Map.new(nodes, fn {name, node} -> {name, node.source} end)

    entries =
      case Ternlo.Project.check(sources) do
        {:ok, entries} -> entries
        _ -> reject("invalid worker source")
      end

    code =
      Enum.reduce(entries, %{}, fn %{path: name, checked: checked}, compiled ->
        Map.put(compiled, name, worker(checked, compiled))
      end)

    packages =
      for {name, node} <- Enum.sort(nodes) do
        %{
          name: name,
          source: "packages/" <> name,
          version: node.version,
          metadata: node.hash,
          source_sha256: digest(node.source),
          dependencies: Enum.map(node.deps, &elem(&1, 0)),
          artifact_sha256: digest(code[name]),
          mode: "isolated"
        }
      end

    roots = Enum.map(app.deps, &elem(&1, 0))

    lock =
      Ternlo.Metadata.encode(%{
        format: 1,
        target: "linux",
        otp: System.otp_release(),
        binding: @binding,
        host: app.name,
        manifest_sha256: app.hash,
        roots: roots,
        packages: packages
      }) <> "\n"

    workers =
      for root <- roots, into: %{} do
        artifact = code[root]
        {root, {artifact, :crypto.hash(:sha256, artifact)}}
      end

    %{lock: lock, digest: digest(lock), workers: workers}
  end

  defp visit({name, version}, root, stack, seen) do
    cond do
      name in stack ->
        reject("cyclic dependency")

      Map.has_key?(seen, name) ->
        if seen[name].version != version, do: reject("incompatible versions")
        seen

      length(stack) >= 16 or map_size(seen) >= 64 ->
        reject("dependency budget exceeded")

      true ->
        path = directory(directory(root, "packages"), name)
        meta = manifest(path)

        if meta.name != name or meta.version != version,
          do: reject("dependency identity mismatch")

        source = read(path, "worker.ternlo", 8192)

        tree =
          case Ternlo.parse(source) do
            {:ok, tree} -> tree
            _ -> reject("invalid package source")
          end

        imports = for %{kind: :import, fields: f} <- tree.fields.items, do: Imports.path(f.name)
        expected = Enum.map(meta.deps, fn {n, _} -> "pkg." <> n end)

        if Imports.name(tree) != "pkg." <> name or Enum.sort(imports) != expected,
          do: reject("module or dependency edge mismatch")

        seen = Map.put(seen, name, Map.put(meta, :source, source))
        Enum.reduce(meta.deps, seen, &visit(&1, root, [name | stack], &2))
    end
  end

  # A deliberately small TOML profile. No executable hooks, network sources,
  # policy keys, arbitrary paths or implicit version resolution.
  defp manifest(dir) do
    raw = read(dir, "project.toml", 8192)
    if not String.valid?(raw), do: reject("invalid metadata encoding")

    lines =
      String.split(raw, "\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))

    {headers, rows} = Enum.split_while(lines, &(&1 != "[dependencies]"))

    fields =
      Enum.reduce(headers, %{}, fn line, fields ->
        case Regex.run(~r/^(name|version)\s*=\s*"([^"]+)"$/, line) do
          [_, key, value] when not is_map_key(fields, key) -> Map.put(fields, key, value)
          _ -> reject("unknown or repeated metadata")
        end
      end)

    unless Regex.match?(@name, fields["name"] || "") and
             Regex.match?(@version, fields["version"] || ""),
           do: reject("invalid name or version")

    deps =
      for line <- Enum.drop(rows, 1) do
        case Regex.run(@dependency, line) do
          [_, name, version, path] ->
            unless Regex.match?(@version, version) and path == "packages/" <> name,
              do: reject("expected exact version and canonical source")

            {name, version}

          _ ->
            reject("invalid isolated dependency")
        end
      end

    if map_size(Map.new(deps)) != length(deps), do: reject("duplicate dependency")
    %{name: fields["name"], version: fields["version"], hash: digest(raw), deps: Enum.sort(deps)}
  end

  defp directory(root, name) do
    path = Path.join(root, name)

    unless match?({:ok, %{type: :directory}}, File.lstat(path)),
      do: reject("missing or linked directory")

    path
  end

  defp read(dir, name, limit) do
    path = Path.join(dir, name)

    case File.lstat(path) do
      {:ok, %{type: :regular, size: n}} when n <= limit ->
        case File.open(path, [:binary, :read], &IO.binread(&1, limit + 1)) do
          {:ok, b} when is_binary(b) and byte_size(b) == n -> b
          _ -> reject("unreadable package input")
        end

      _ ->
        reject("missing, linked or oversized #{name}")
    end
  end

  defp worker(
         %{
           tree: %{fields: %{items: [%{kind: :function, fields: f}]}},
           functions: %{"run" => sig}
         },
         compiled
       ) do
    unless f.public and f.pure and sig.args == ["Int"] and sig.result == "Int" and
             f.generics == [] and
             hd(f.params).fields.default == nil and is_nil(f.error),
           do: reject("worker requires pub pure fn run(x: Int) -> Int")

    bytes = emit(f.body, hd(f.params).fields.name.text, compiled)
    if byte_size(bytes) > 4096, do: reject("artifact exceeds 4096 bytes")
    bytes
  end

  defp worker(_, _), do: reject("expected one worker function")

  defp emit(%{kind: k, fields: %{items: [x]}}, var, libs) when k in [:group, :block],
    do: emit(x, var, libs)

  defp emit(%{kind: :reference, fields: %{token: %{text: name}}}, name, _), do: <<1>>

  defp emit(%{kind: :literal, fields: %{token: %{kind: :int} = tok}}, _, _) do
    if byte_size(tok.text) > 32, do: reject("worker integer out of range")
    n = Ternlo.Literal.value(tok)
    if n > 9_223_372_036_854_775_807, do: reject("worker integer out of range")
    <<2, n::64>>
  end

  defp emit(%{kind: :binary_op, fields: f}, var, libs) do
    op = %{"+" => 3, "-" => 4, "*" => 5}[f.op.text] || reject("unsupported worker operator")
    a = emit(f.left, var, libs)
    b = emit(f.right, var, libs)
    bounded(a <> b <> <<op>>)
  end

  defp emit(
         %{
           kind: :call,
           fields: %{target: %{kind: :reference, fields: %{token: tok}}, args: [arg]}
         },
         var,
         libs
       ) do
    case String.split(tok.text, ".") do
      ["pkg", name, "run"] ->
        code = libs[name] || reject("unresolved worker call")
        inline(code, emit(arg, var, libs), <<>>)

      _ ->
        reject("unsupported worker call")
    end
  end

  defp emit(_, _, _), do: reject("unsupported expression in isolated integer worker")
  defp inline(<<>>, _, acc), do: acc
  defp inline(<<1, t::binary>>, arg, acc), do: inline(t, arg, bounded(acc <> arg))

  defp inline(<<2, n::64, t::binary>>, arg, acc),
    do: inline(t, arg, bounded(<<acc::binary, 2, n::64>>))

  defp inline(<<op, t::binary>>, arg, acc), do: inline(t, arg, bounded(<<acc::binary, op>>))
  defp bounded(b) when byte_size(b) <= 4096, do: b
  defp bounded(_), do: reject("expanded artifact too large")
  defp reject(reason), do: Mix.raise("K6001 " <> reason)
end
