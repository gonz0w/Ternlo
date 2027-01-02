defmodule Ternlo.Workspace do
  @moduledoc "Read-only project analysis shared by the editor, offline docs and REPL."
  alias Ternlo.{Node, BootstrapLexer, Project, SQL}
  alias Ternlo.Checker.{Imports, Types}

  def files(path) do
    path = Path.expand(path)

    if File.dir?(path) do
      dir = if File.dir?(Path.join(path, "src")), do: Path.join(path, "src"), else: path
      Path.wildcard(Path.join(dir, "**/*.ternlo"))
    else
      [path]
    end
  end

  def packaged?(root),
    do: Enum.any?(~w(ternlo.json ternlo.lock ternlo.approved), &File.exists?(Path.join(root, &1)))

  def root(file, boundary) do
    dir = Path.dirname(file)

    cond do
      Path.basename(dir) == "src" and Path.basename(Path.expand("../../..", dir)) == ".ternlo" ->
        Path.expand("../../../..", dir)

      File.regular?(Path.join(dir, "web.json")) or File.regular?(Path.join(dir, "project.toml")) ->
        dir

      Path.basename(dir) == "src" and Path.basename(Path.dirname(Path.dirname(dir))) == "packages" and
          packaged?(Path.expand("../../..", dir)) ->
        Path.expand("../../..", dir)

      Path.basename(dir) == "src" ->
        Path.dirname(dir)

      dir == boundary or Path.dirname(dir) == dir or not inside?(dir, boundary) ->
        dir

      true ->
        root(dir, boundary)
    end
  end

  def inside?(path, dir),
    do: path == dir or String.starts_with?(path, String.trim_trailing(dir, "/") <> "/")

  def sources(root, buffers \\ %{}) do
    {sources, _} = snapshot(root, buffers)
    sources
  end

  defp snapshot(root, buffers) do
    if packaged?(root) do
      plan = Ternlo.Ecosystem.verify(root)
      base = plan.sources

      sources =
        Map.new(base, fn {path, saved} ->
          overlay = Map.get(buffers, path, saved)

          if registry?(root, path) and overlay != saved,
            do: raise(ArgumentError, "read-only package")

          {path, overlay}
        end)

      {sources, plan.digest}
    else
      dir = if File.dir?(Path.join(root, "src")), do: Path.join(root, "src"), else: root

      paths =
        files(root) ++
          Enum.filter(Map.keys(buffers), &(inside?(&1, dir) and Path.extname(&1) == ".ternlo"))

      sources =
        Map.new(Enum.uniq(paths), fn path ->
          {path, Map.get_lazy(buffers, path, fn -> Ternlo.CLI.source(path) end)}
        end)

      {sources, nil}
    end
  end

  def registry?(root, path), do: inside?(path, Path.join(root, ".ternlo"))

  def queries(root) do
    if File.regular?(Path.join(root, "web.json")), do: Ternlo.CLI.load_queries(root), else: %{}
  end

  def analyze(root, buffers \\ %{}) do
    {sources, digest} = snapshot(root, buffers)
    queries = queries(root)

    with {:ok, entries} <- Project.check(sources, queries) do
      index = %{
        lock_digest: digest,
        defs: %{},
        uses: %{},
        imports: %{},
        modules: %{},
        sources: sources,
        queries: queries,
        root: root
      }

      index = Enum.reduce(entries, index, &index_file/2)
      {:ok, libraries(index)}
    end
  end

  @doc "Index already checked project entries without loading sources again."
  def checked_index(root, entries) do
    sources = Map.new(entries, &{&1.path, &1.source})

    index = %{
      root: root,
      sources: sources,
      defs: %{},
      uses: %{},
      imports: %{},
      modules: %{},
      calls: %{},
      declarations: %{}
    }

    Enum.reduce(entries, index, &index_file/2)
  end

  defp libraries(index) do
    ops = Ternlo.Stdlib.operations(index.queries)

    Enum.reduce(ops, index, fn {mod, names}, acc ->
      Enum.reduce(names, acc, fn name, a ->
        key = mod <> "." <> name
        sql = mod == "std.sql"

        {args, result} =
          if sql,
            do: SQL.signature(index.queries, name, nil),
            else: Ternlo.Checker.Core.signature(key, nil)

        vars =
          Enum.flat_map(args ++ [result], &Types.variables/1)
          |> Enum.uniq()
          |> Enum.with_index()
          |> Map.new(fn {v, i} -> {v, Enum.at(~w(T U E), i, "T")} end)

        show = fn t -> Types.show(Types.replace(t, vars)) end
        sig = key <> "(" <> Enum.map_join(args, ", ", show) <> ") -> " <> show.(result)
        path = if sql, do: Path.join([a.root, "sql/queries", name <> ".sql"])

        d = %{
          name: name,
          mod: mod,
          path: path,
          start: 0,
          stop: 0,
          public: true,
          kind: :function,
          sig: sig,
          doc:
            if(sql,
              do: "Checked SQL. The database grant supplies the first two scope parameters.",
              else: "Standard library"
            )
        }

        put_in(a, [:defs, key], d)
      end)
    end)
  end

  defp index_file(%{checked: checked, source: source, path: path}, index) do
    mod = Imports.name(checked.tree)
    {:ok, raw} = Ternlo.parse(source)

    {aliases, index} =
      Enum.reduce(raw.fields.items, {%{}, index}, fn
        %{kind: :import, fields: f}, {aliases, i} ->
          target = Imports.path(f.name)

          if f.members == [] do
            {Map.put(aliases, (f.alias || List.last(f.name)).text, target), i}
          else
            Enum.reduce(f.members, {aliases, i}, fn t, {a, idx} ->
              key = target <> "." <> t.text
              {Map.put(a, t.text, key), use_at(idx, path, t, key)}
            end)
          end

        _, acc ->
          acc
      end)

    index = %{
      index
      | imports: Map.put(index.imports, path, aliases),
        modules: Map.put(index.modules, path, mod)
    }

    ctx = %{
      path: path,
      mod: mod,
      source: source,
      checked: checked,
      env: %{},
      limit: byte_size(source)
    }

    # Lowered actor adapters and interface helpers reuse unrelated source spans.
    # The query API only promises definitions present in the physical source.
    declared =
      if Map.has_key?(index, :declarations) do
        for %{kind: kind, fields: %{name: %Ternlo.Token{} = t}} <- raw.fields.items,
            into: MapSet.new(),
            do: {kind, t.start, t.text}
      end

    Enum.reduce(checked.tree.fields.items, index, fn item, i ->
      f = item.fields

      if String.starts_with?(f.name.text, "$") or
           (declared != nil and
              not MapSet.member?(declared, {item.kind, f.name.start, f.name.text})) do
        i
      else
        key = mod <> "." <> f.name.text
        finish = if item.kind == :function, do: f.body.start, else: item.stop
        signature = source |> binary_part(item.start, finish - item.start) |> String.trim()

        signature =
          if Map.get(f, :opaque, false), do: "pub opaque type " <> f.name.text, else: signature

        d = %{
          name: f.name.text,
          mod: mod,
          path: path,
          start: f.name.start,
          stop: f.name.stop,
          public: f.public,
          kind: item.kind,
          sig: signature,
          doc: doc(source, item.start)
        }

        i = define(i, key, d)
        c = Map.put(%{ctx | limit: item.stop}, :owner, key)

        i =
          if Map.has_key?(i, :declarations),
            do: put_in(i, [:declarations, key], {item, checked.table}),
            else: i

        if item.kind == :function do
          sig = checked.functions[f.name.text]

          {c, i} =
            Enum.zip(f.params, sig.args)
            |> Enum.reduce({c, i}, fn {p, type}, {env, idx} ->
              bind(env, walk(p, env, idx), p.fields.name, type, :parameter)
            end)

          i = walk([f.output, f.error, Map.get(f, :contracts, [])], c, i)
          walk(f.body, c, i)
        else
          walk(item, c, i)
        end
      end
    end)
  end

  defp doc(src, at) do
    src
    |> binary_part(0, at)
    |> String.trim_trailing()
    |> String.split("\n")
    |> Enum.reverse()
    |> Enum.take_while(&String.starts_with?(String.trim_leading(&1), "///"))
    |> Enum.reverse()
    |> Enum.map_join("\n", fn s ->
      s |> String.trim() |> String.trim_leading("///") |> String.trim_leading()
    end)
  end

  defp define(i, key, d) do
    i = put_in(i, [:defs, key], d)
    put_in(i, [:uses, {d.path, d.start}], {key, d.stop})
  end

  defp use_at(i, path, t, key), do: put_in(i, [:uses, {path, t.start}], {key, t.stop})
  defp qualify(c, name), do: if(String.contains?(name, "."), do: name, else: c.mod <> "." <> name)
  defp ty(c, n), do: Map.get(c.checked.types, {n.start, n.stop}, "?")

  defp bind(c, i, t, type, kind) do
    key = {c.path, t.start}

    d = %{
      name: t.text,
      mod: c.mod,
      path: c.path,
      start: t.start,
      stop: t.stop,
      limit: c.limit,
      public: false,
      kind: kind,
      sig: t.text <> ": " <> Types.show(type),
      type: type,
      doc: ""
    }

    {%{c | env: Map.put(c.env, t.text, key)}, define(i, key, d)}
  end

  defp pattern(%Node{kind: :binding, fields: f} = n, {c, i}),
    do: bind(c, i, f.name, ty(c, n), :variable)

  defp pattern(%Node{kind: k, fields: f}, {c, i}) when k in [:constructor, :record_pattern] do
    Enum.reduce(f.args, {c, use_at(i, c.path, f.name, qualify(c, f.name.text))}, &pattern/2)
  end

  defp pattern(%Node{fields: f}, acc), do: Enum.reduce(Map.values(f), acc, &pattern/2)
  defp pattern(xs, acc) when is_list(xs), do: Enum.reduce(xs, acc, &pattern/2)
  defp pattern(_, acc), do: acc

  defp walk(%Node{kind: :block, fields: f} = n, c, i) do
    {_, i} =
      Enum.reduce(f.items, {%{c | limit: n.stop}, i}, fn
        %{kind: :let, fields: b}, {env, idx} ->
          pattern(b.pattern, {env, walk([b.type, b.value], env, idx)})

        item, {env, idx} ->
          {env, walk(item, env, idx)}
      end)

    i
  end

  defp walk(%Node{kind: k, fields: f} = n, c, i) when k in [:arm, :comprehension, :loop] do
    i = walk(Map.get(f, :source), c, i)
    {c, i} = pattern(f.pattern, {%{c | limit: n.stop}, i})
    walk([Map.get(f, :guard), f.body], c, i)
  end

  defp walk(%Node{kind: :lambda, fields: f} = n, c, i) do
    {_, types} = ty(c, n)

    {c, i} =
      Enum.zip(f.params, types)
      |> Enum.reduce({%{c | limit: n.stop}, i}, fn {p, t}, {env, idx} ->
        bind(env, idx, p, t, :parameter)
      end)

    walk(f.body, c, i)
  end

  defp walk(
         %Node{kind: k, fields: %{target: %{kind: :reference, fields: %{token: t}}} = f},
         c,
         %{calls: _} = i
       )
       when k in [:call, :pipeline] do
    walk(Map.values(f), c, put_in(i, [:calls, {c.path, t.start}], c.owner))
  end

  defp walk(%Node{kind: :reference, fields: %{token: t}}, c, i),
    do: use_at(i, c.path, t, Map.get(c.env, t.text, qualify(c, t.text)))

  defp walk(%Node{kind: :type, fields: f}, c, i),
    do: walk(f.args, c, use_at(i, c.path, f.name, qualify(c, f.name.text)))

  defp walk(%Node{kind: :member, fields: f}, c, i) do
    i = walk(f.receiver, c, i)
    owner = Types.base(ty(c, f.receiver))

    if is_binary(owner),
      do: use_at(i, c.path, f.name, qualify(c, owner) <> "." <> f.name.text),
      else: i
  end

  defp walk(%Node{kind: :record, fields: f}, c, i) do
    Enum.reduce(f.fields, i, fn field, idx ->
      t = field.fields.name
      sig = binary_part(c.source, field.start, field.stop - field.start)

      d = %{
        name: t.text,
        mod: c.mod,
        path: c.path,
        start: t.start,
        stop: t.stop,
        kind: :property,
        public: f.public and not Map.get(f, :opaque, false),
        sig: sig,
        doc: "",
        owner: qualify(c, f.name.text)
      }

      walk(field, c, define(idx, d.owner <> "." <> t.text, d))
    end)
  end

  defp walk(%Node{fields: f}, c, i), do: walk(Map.values(f), c, i)
  defp walk(xs, c, i) when is_list(xs), do: Enum.reduce(xs, i, &walk(&1, c, &2))
  defp walk(_, _, i), do: i

  def at(i, path, offset) do
    Enum.find_value(i.uses, fn
      {{^path, from}, {key, to}} when from <= offset and offset <= to ->
        if d = i.defs[key], do: {key, d, from, to}

      _ ->
        nil
    end)
  end

  def valid_name?(name) do
    case BootstrapLexer.scan(name) do
      {:ok, [%{kind: :name, text: ^name}, %{kind: :eof}]} -> true
      _ -> false
    end
  end
end
