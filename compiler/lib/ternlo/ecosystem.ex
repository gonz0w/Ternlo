defmodule Ternlo.Ecosystem do
  @moduledoc "Reviewed first-party source graphs. Isolated M6 workers use a separate format."
  alias Ternlo.Registry, as: R
  alias Ternlo.Checker.Imports
  import Ternlo.Registry, only: [fail: 1]
  @fields ~w(name version dependencies capabilities)
  @config ~w(workspace registry publishers allow)
  @caps ~w(cluster database http input output supervisor packages service grants)
  def active?(root), do: File.exists?(Path.join(root, "ternlo.json"))

  defp name!(s) do
    unless is_binary(s) and Regex.match?(~r/\A[a-z][a-z0-9_]{0,47}\z/, s),
      do: fail("invalid package name")

    s
  end

  defp version!(v) do
    unless is_binary(v) and byte_size(v) <= 48 and
             match?({:ok, %Version{build: nil}}, Version.parse(v)),
           do: fail("invalid version")

    v
  end

  def requirement("^" <> v) do
    a = Version.parse!(version!(v))

    upper =
      cond do
        a.major > 0 -> "#{a.major + 1}.0.0"
        a.minor > 0 -> "0.#{a.minor + 1}.0"
        true -> "0.0.#{a.patch + 1}"
      end

    requirement(">= #{v} and < #{upper}")
  end

  def requirement(s) when is_binary(s) and byte_size(s) <= 160 do
    case Version.parse_requirement(s) do
      {:ok, r} -> r
      _ -> fail("invalid version constraint #{s}")
    end
  end

  def requirement(_), do: fail("invalid version constraint")
  def matches?(v, s), do: Version.match?(v, requirement(s), allow_pre: false)

  defp caps!(cs) do
    unless is_list(cs) and cs == Enum.uniq(cs) and Enum.all?(cs, &(&1 in @caps)),
      do: fail("invalid capabilities")

    cs
  end

  def manifest(m, root \\ false) do
    allowed = if root, do: @fields ++ @config, else: @fields

    unless is_map(m) and Map.keys(m) -- allowed == [] and is_map(m["dependencies"]) and
             map_size(m["dependencies"]) <= 64,
           do: fail("invalid manifest fields")

    name!(m["name"])
    version!(m["version"])
    caps!(m["capabilities"])

    for {name, range} <- m["dependencies"] do
      name!(name)
      requirement(range)
    end

    if root do
      members = m["workspace"] || []

      unless is_list(members) and length(members) <= 64 and members == Enum.uniq(members) and
               is_map(m["allow"] || %{}) and is_map(m["publishers"] || %{}),
             do: fail("invalid workspace policy")

      Enum.each(members, &name!/1)
      for {n, cs} <- m["allow"] || %{}, do: {name!(n), caps!(cs)}

      for {n, k} <- m["publishers"] || %{} do
        name!(n)

        unless is_binary(k) and match?({:ok, <<_::256>>}, Base.decode64(k)),
          do: fail("invalid publisher pin")
      end
    end

    m
  end

  defp config(root) do
    if File.exists?(Path.join(root, "project.toml")),
      do: fail("cannot combine worker and source graphs")

    Path.join(root, "ternlo.json") |> R.read() |> R.decode() |> manifest(true)
  end

  defp member(root, name),
    do: Path.join(R.directory(Path.join(root, "packages")), name) |> R.directory()

  defp local(dir, m \\ nil) do
    m = m || Path.join(dir, "ternlo.json") |> R.read() |> R.decode() |> manifest()
    src = R.directory(Path.join(dir, "src"))
    names = source_files(src, 0)
    if length(names) > 64, do: fail("too many package files")

    {files, _} =
      Enum.map_reduce(names, 0, fn file, total ->
        data = R.read(Path.join(src, file))
        size = total + byte_size(data)
        if size > 2_097_152, do: fail("package sources exceed 2 MiB")
        {{file, data}, size}
      end)

    files = Map.new(files)
    %{"manifest" => m, "files" => files}
  end

  defp source_files(_, depth) when depth > 8, do: fail("source path too deep")

  defp source_files(dir, depth) do
    Enum.flat_map(File.ls!(dir), fn name ->
      path = Path.join(dir, name)

      case File.lstat!(path).type do
        :directory -> Enum.map(source_files(path, depth + 1), &Path.join(name, &1))
        :regular -> [name]
        _ -> fail("linked or invalid source #{name}")
      end
    end)
  end

  def local_files(path) do
    root = Path.expand(path)
    c = config(root)
    dirs = [root | Enum.map(c["workspace"] || [], &member(root, &1))]

    for dir <- dirs,
        src = R.directory(Path.join(dir, "src")),
        file <- source_files(src, 0),
        String.ends_with?(file, ".ternlo"),
        do: Path.join(src, file)
  end

  defp package(body, origin, digest, dir) do
    unless is_map(body) and map_size(body) == 2 and is_map(body["files"]) and
             map_size(body["files"]) in 1..64,
           do: fail("invalid source bundle")

    m = manifest(body["manifest"], origin == "root")
    name = m["name"]

    sources =
      for {f, data} <- body["files"], into: %{} do
        unless Regex.match?(
                 ~r/\A(?:[a-z][a-z0-9_]{0,63}\/){0,8}[a-z][a-z0-9_]{0,63}\.ternlo\z/,
                 f
               ) and is_binary(data) and
                 byte_size(data) <= 1_048_576,
               do: fail("invalid source file in #{name}")

        {Path.join([dir, "src", f]), data}
      end

    info =
      for {path, data} <- sources do
        case Ternlo.parse(data) do
          {:ok, tree} ->
            imports =
              for %{kind: :import, fields: f} <- tree.fields.items, do: Imports.path(f.name)

            {Imports.name(tree), imports}

          {:error, ds} ->
            Ternlo.CLI.errors(ds, path, data)
            fail("could not parse #{name}")
        end
      end

    modules = Enum.map(info, &elem(&1, 0)) |> Enum.sort()

    if Enum.any?(modules, &String.starts_with?(&1, ["std.", "pkg."])),
      do: fail("reserved module namespace")

    imports = Enum.flat_map(info, &elem(&1, 1)) |> Enum.uniq() |> Enum.sort()

    %{
      m: m,
      origin: origin,
      sha: digest || R.hash(R.encode(body)),
      sources: sources,
      modules: modules,
      imports: imports,
      body: body
    }
  end

  defp load(root, c, n, v, mode, hash) do
    if n in (c["workspace"] || []) do
      dir = member(root, n)
      b = local(dir)
      unless b["manifest"]["name"] == n, do: fail("workspace name mismatch #{n}")
      package(b, "workspace", nil, dir)
    else
      {b, d} = R.load(root, c, n, v, if(mode == :review, do: :offline, else: mode), hash)
      package(b, "registry", d, Path.join([root, ".ternlo", n, v]))
    end
  end

  defp constraints(selected) do
    for {_, p} <- selected, {n, r} <- p.m["dependencies"], reduce: %{} do
      acc -> Map.update(acc, n, [r], &[r | &1])
    end
  end

  defp fits(v, ranges), do: Enum.all?(ranges, &matches?(v, &1))

  defp solve(root, c, selected, budget) do
    if map_size(selected) > 65 or :counters.get(budget, 1) >= 512,
      do: fail("dependency solver limit")

    :counters.add(budget, 1, 1)
    req = constraints(selected)
    remaining = Enum.sort(Map.keys(req) -- Map.keys(selected))

    cond do
      Enum.any?(req, fn {n, rs} ->
        Map.has_key?(selected, n) and not fits(selected[n].m["version"], rs)
      end) ->
        nil

      remaining == [] ->
        selected

      true ->
        n = hd(remaining)

        candidates =
          if n in (c["workspace"] || []) do
            [nil]
          else
            R.versions(root, c, n)
            |> Enum.map(&version!/1)
            |> Enum.uniq()
            |> Enum.filter(&fits(&1, req[n]))
            |> Enum.sort({:desc, Version})
          end

        Enum.find_value(candidates, fn v ->
          p = load(root, c, n, v, :resolve, nil)
          solve(root, c, Map.put(selected, n, p), budget)
        end)
    end
  end

  defp visit(n, all, stack, seen) do
    if n in stack, do: fail("dependency cycle through #{n}")

    if MapSet.member?(seen, n) do
      seen
    else
      Enum.reduce(
        Map.keys(all[n].m["dependencies"]),
        MapSet.put(seen, n),
        &visit(&1, all, [n | stack], &2)
      )
    end
  end

  defp web_inputs(root) do
    if File.regular?(Path.join(root, "web.json")) do
      sql = R.directory(Path.join(root, "sql"))

      paths =
        for folder <- ["queries", "migrations"],
            dir = Path.join(sql, folder),
            File.exists?(dir),
            file <- File.ls!(R.directory(dir)),
            String.ends_with?(file, ".sql"),
            do: Path.join(["sql", folder, file])

      Map.new(["web.json", "sql/schema.json" | paths], fn file ->
        {file, R.hash(R.read(Path.join(root, file)))}
      end)
    else
      %{}
    end
  end

  defp validate(root, c, all) do
    for {n, rs} <- constraints(all) do
      unless Map.has_key?(all, n) and fits(all[n].m["version"], rs),
        do: fail("unsatisfied dependency #{n}")
    end

    seen = visit(c["name"], all, [], MapSet.new())

    if MapSet.size(seen) != map_size(all) or (c["workspace"] || []) -- Map.keys(all) != [],
      do: fail("unreachable workspace or lock entry")

    pairs = for {n, p} <- all, mod <- p.modules, do: {mod, n}
    owners = Map.new(pairs)
    if length(pairs) != map_size(owners), do: fail("duplicate module")

    for {n, p} <- all do
      deps =
        for mod <- p.imports,
            not String.starts_with?(mod, "std."),
            owners[mod] != n,
            do: owners[mod]

      unless Enum.sort(Enum.uniq(deps)) == Enum.sort(Map.keys(p.m["dependencies"])),
        do: fail("imports do not match dependencies in #{n}")

      if n != c["name"] and "cluster" in p.m["capabilities"],
        do: fail("only the root may delegate cluster operations")

      if n != c["name"] and "grants" in p.m["capabilities"],
        do: fail("only the root may hold aggregate Grants, pass a scoped handle to #{n}")

      if n != c["name"] and p.m["capabilities"] -- (c["allow"][n] || []) != [],
        do: fail("capability policy denies #{n}")
    end

    sources = Enum.reduce(all, %{}, fn {_, p}, acc -> Map.merge(acc, p.sources) end)
    inputs = web_inputs(root)
    queries = Ternlo.Workspace.queries(root)

    entries =
      case Ternlo.Project.check(sources, queries) do
        {:ok, es} ->
          es

        {:error, file, ds} ->
          Ternlo.CLI.errors(ds, file, sources[file])
          fail("package check failed")
      end

    for entry <- entries,
        not Map.has_key?(Ternlo.Stdlib.sources(), Imports.name(entry.checked.tree)) do
      n = owners[Imports.name(entry.checked.tree)]

      implicit =
        for mod <- all[n].imports,
            cap =
              %{
                "std.cluster" => "cluster",
                "std.http" => "http",
                "std.sql" => "database",
                "std.db" => "database"
              }[mod],
            do: cap

      inferred = entry.checked.types |> Map.values() |> Enum.flat_map(&type_caps/1)
      required = Enum.uniq(implicit ++ inferred ++ effects(entry.checked.tree))
      missing = required -- all[n].m["capabilities"]
      if missing != [], do: fail("undeclared capabilities in #{n} #{Enum.join(missing, ", ")}")
    end

    lock = lock_data(c, all, inputs)
    bytes = R.encode(lock)

    %{
      all: all,
      entries: entries,
      sources: sources,
      lock: bytes,
      digest: R.hash(bytes),
      workers: %{},
      data: lock
    }
  end

  @doc false
  def lock_data(c, all, inputs) do
    std =
      Enum.flat_map(all, fn {_, p} -> p.imports end)
      |> Enum.uniq()
      |> Enum.filter(&String.starts_with?(&1, "std."))
      |> Enum.sort()

    packages =
      for {n, p} <- all, into: %{} do
        {n,
         Map.merge(Map.take(p.m, ~w(version dependencies capabilities)), %{
           "origin" => p.origin,
           "sha256" => p.sha,
           "modules" => p.modules,
           "publisher" => if(p.origin == "registry", do: c["publishers"][n]),
           "stdlib" => Enum.filter(p.imports, &(&1 in std))
         })}
      end

    lock = %{
      "format" => 1,
      "root" => c["name"],
      "otp" => System.otp_release(),
      "compiler" => to_string(Application.spec(:ternlo, :vsn)),
      "packages" => packages,
      "web_inputs" => inputs,
      "stdlib" =>
        Map.new(Ternlo.Stdlib.groups(), fn {k, ms} -> {k, Enum.filter(ms, &(&1 in std))} end)
    }

    hashes =
      for {name, {_, src}} <- Map.take(Ternlo.Stdlib.sources(), std),
          into: %{},
          do: {name, R.hash(src)}

    if map_size(hashes) > 0, do: Map.put(lock, "stdlib_sources", hashes), else: lock
  end

  defp effects(%Ternlo.Node{kind: k, fields: f}) do
    cap =
      case {k, f} do
        {:runtime, %{op: :line}} -> "output"
        {:runtime, %{op: :package_call}} -> "packages"
        {:runtime, %{op: :read_all}} -> "input"
        {:runtime, %{op: op}} when op in [:put_reading, :get_reading] -> "service"
        {:runtime, %{op: op}} when op in [:start, :resolve] -> "supervisor"
        {:using, _} -> "input"
        _ -> nil
      end

    List.wrap(cap) ++ effects(Map.values(f))
  end

  defp effects(%Ternlo.Token{text: t}), do: type_caps(t)
  defp effects(xs) when is_list(xs), do: Enum.flat_map(xs, &effects/1)
  defp effects(_), do: []

  defp type_caps({"Remote", _}), do: ["cluster"]
  defp type_caps({_, args}), do: Enum.flat_map(args, &type_caps/1)

  defp type_caps(t) do
    List.wrap(
      %{
        "RemoteClassifier" => "cluster",
        "Database" => "database",
        "HttpClient" => "http",
        "ReadFile" => "input",
        "Grants" => "grants",
        "Output" => "output",
        "Packages" => "packages",
        "SupervisorGrant" => "supervisor",
        "ReadingRepo" => "service",
        "RemoteReadings" => "service"
      }[t]
    )
  end

  def resolve(path) do
    root = Path.expand(path)
    c = config(root)
    app = package(local(root, c), "root", nil, root)

    selected =
      solve(root, c, %{c["name"] => app}, :counters.new(1, [])) || fail("no compatible versions")

    plan = validate(root, c, selected)
    R.replace(Path.join(root, "ternlo.lock"), plan.lock)
    plan
  end

  def verify(path, mode \\ :offline) do
    root = Path.expand(path)
    c = config(root)
    bytes = R.read(Path.join(root, "ternlo.lock"))
    decoded = R.decode(bytes)
    pkgs = is_map(decoded) && decoded["packages"]
    unless is_map(pkgs) and map_size(pkgs) <= 65, do: fail("invalid lock")
    app = package(local(root, c), "root", nil, root)

    all =
      for {n, p} <- pkgs, into: %{} do
        name!(n)
        unless is_map(p), do: fail("invalid locked package")
        version!(p["version"])

        unless is_binary(p["sha256"]) and Regex.match?(~r/\A[a-f0-9]{64}\z/, p["sha256"]),
          do: fail("invalid lock digest")

        {n, if(n == c["name"], do: app, else: load(root, c, n, p["version"], mode, p["sha256"]))}
      end

    unless Map.has_key?(all, c["name"]), do: fail("missing root")
    plan = validate(root, c, all)
    check_lock!(root, bytes, plan.lock, mode)
    plan
  end

  @doc false
  def check_lock!(root, bytes, expected, mode) do
    digest = R.hash(expected)
    unless bytes == expected, do: fail("lock mismatch, review sources and resolve again")

    approval = Path.join(root, "ternlo.approved")
    pin = System.get_env("TERNLO_APPROVED_LOCK")

    if mode == :offline and pin != nil and pin != digest,
      do: fail("lock differs from operator pin")

    if mode == :offline and
         (not File.regular?(approval) or R.read(approval) != digest <> "\n"),
       do: fail("review and approve lock #{digest}")

    :ok
  end

  def approve(path, hash) do
    p = verify(path, :review)
    if p.digest != hash, do: fail("approval digest mismatch")
    R.replace(Path.join(path, "ternlo.approved"), hash <> "\n")
    p
  end
end
