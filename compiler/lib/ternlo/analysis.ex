defmodule Ternlo.Analysis do
  @moduledoc "Read-only v1 analysis of saved sources accepted by the offline CLI."
  alias Ternlo.{CLI, CheckReport, Ecosystem, Editor, Workspace}
  alias Ternlo.Checker.{Imports, Obligations, Types}

  def query(path, key, opts \\ []) do
    options = Map.new(opts)
    offset = Map.get(options, :offset, 0)
    limit = Map.get(options, :limit, 25)
    buffers = Map.get(options, :buffers, %{})

    cond do
      Map.get(options, :schema, 1) != 1 ->
        error("unsupported_schema")

      map_size(options) != length(opts) or
        Map.keys(options) -- [:offset, :limit, :snapshot, :schema, :buffers] != [] or
        not is_map(buffers) or not is_integer(offset) or offset < 0 or
        (offset > 0 and not is_binary(options[:snapshot])) or limit not in 1..100 ->
        error("invalid_options")

      true ->
        with {:ok, index} <- open(path) do
          if stale?(index, options[:snapshot], buffers) do
            error("stale", %{freshness: "stale"})
          else
            lookup(index, key, offset, limit)
          end
        end
    end
  end

  def error(reason, fields \\ %{}) do
    status = if reason in ["not_found", "rejected"], do: 1, else: 2
    {status, Map.merge(%{schema: 1, error: reason, freshness: "unavailable"}, fields)}
  end

  def open(path) do
    path = Path.expand(path)
    root = if File.dir?(path), do: path, else: Path.dirname(path)

    case CLI.check_result(path) do
      {:ok, entries} ->
        {:ok, index(root, entries)}

      {:error, file, ds, source} ->
        error("rejected", %{
          diagnostics: CheckReport.diagnostics(root, file, source, ds),
          units: "utf-16"
        })
    end
  rescue
    _ in [Mix.Error, File.Error, ArgumentError] -> error("input_unavailable")
  end

  def index(root, entries) do
    local =
      Enum.reject(entries, &Map.has_key?(Ternlo.Stdlib.sources(), Imports.name(&1.checked.tree)))

    unless local != [] and Enum.all?(local, &Workspace.inside?(&1.path, root)),
      do: Mix.raise("unsupported project sources")

    queries = Map.fetch!(hd(local).checked.tree.fields, :queries)
    index = Workspace.checked_index(root, local)

    inputs =
      for e <- entries do
        name = Imports.name(e.checked.tree)

        path =
          if Map.has_key?(Ternlo.Stdlib.sources(), name),
            do: nil,
            else: Path.relative_to(e.path, root)

        {name, path, e.source}
      end

    bytes = :erlang.term_to_binary({1, Enum.sort(inputs), queries}, [:deterministic])
    Map.merge(index, %{snapshot: Ternlo.Packages.digest(bytes), queries: queries})
  end

  defp stale?(i, expected, buffers) do
    (expected != nil and expected != i.snapshot) or
      Enum.any?(buffers, fn {path, text} ->
        not is_binary(path) or not is_binary(text) or
          i.sources[Path.join(i.root, path)] != text
      end)
  end

  defp lookup(i, key, offset, limit) do
    with %{path: file} = d <- i.defs[key], {item, table} <- i.declarations[key] do
      refs =
        for {{path, start} = pos, {^key, stop}} <- i.uses,
            pos != {file, d.start},
            do: {path, start, stop}

      page = refs |> Enum.sort() |> Enum.slice(offset, limit)

      results =
        for {path, start, stop} <- page do
          Map.put(location(i, path, start, stop), :caller, i.calls[{path, start}])
        end

      symbol = %{
        id: key,
        kind: d.kind,
        public: d.public,
        signature: if(d.kind == :function, do: d.sig, else: d.name),
        definition: location(i, file, d.start, d.stop)
      }

      next = if offset + length(page) < length(refs), do: offset + length(page)

      {0,
       %{
         schema: 1,
         snapshot: i.snapshot,
         freshness: "current",
         units: "utf-16",
         coverage: %{scope: "project", dynamic: "unknown", external: "unknown"},
         symbol: Map.merge(symbol, facts(item, table, i.sources[file])),
         references: results,
         next_offset: next
       }}
    else
      _ -> error("not_found", %{snapshot: i.snapshot, freshness: "current"})
    end
  end

  def location(i, path, start, stop) do
    %{path: Path.relative_to(path, i.root), range: Editor.range(i.sources[path], start, stop)}
  end

  defp facts(%{kind: :function, fields: f}, table, _) do
    sig = table.functions[f.name.text]

    authority =
      for {param, type} <- Enum.zip(f.params, sig.args),
          caps = Enum.uniq(Ecosystem.type_caps(type)),
          caps != [],
          do: %{parameter: param.fields.name.text, capabilities: caps}

    %{
      args: Enum.map(sig.args, &Types.show/1),
      result: Types.show(sig.result),
      pure: sig.pure,
      result_obligation: Obligations.contains_result?(sig.result, table),
      authority: authority,
      test: sig.test
    }
  end

  defp facts(%{kind: :actor, fields: f}, table, source) do
    messages =
      for %{fields: h} <- f.handlers do
        {args, reply} = table.actors[f.name.text][h.name.text]

        %{
          name: h.name.text,
          args: Enum.map(args, &Types.show/1),
          reply: reply && Types.show(reply),
          range: Editor.range(source, h.name.start, h.name.stop)
        }
      end

    %{messages: messages}
  end

  defp facts(_, _, _), do: %{}
end
