defmodule Ternlo.Project do
  @moduledoc "Resolve a closed set of sources in dependency order without loading any modules."
  alias Ternlo.{Checker, Diagnostic, IR}
  alias Ternlo.Checker.Imports

  def check(sources, queries \\ %{}) do
    modules =
      Enum.reduce(Enum.sort(sources), %{}, fn {path, source}, acc ->
        tree =
          cached({:parse, Ternlo.BootstrapLexer.active(), source}, fn ->
            unwrap(Ternlo.parse(source), path)
          end)

        tree = %{tree | fields: Map.put(tree.fields, :queries, queries)}
        key = Imports.name(tree)

        if Map.has_key?(Ternlo.Stdlib.sources(), key) or Map.has_key?(acc, key) or
             key in Ternlo.Stdlib.modules() or
             key in [
               "ternlo_db",
               "ternlo_web",
               "ternlo_debug",
               "ternlo_h2",
               "ternlo_parallel",
               "ternlo_mature",
               "ternlo_mesh",
               "ternlo_json",
               "ternlo_client",
               "ternlo_decimal",
               "ternlo_persistent",
               "ternlo_discovery",
               "ternlo_rt",
               "ternlo_worker",
               "ternlo_resource",
               "ternlo_pg",
               "ternlo_remote",
               "ternlo_http",
               "ternlo_service"
             ],
           do: error(path, tree, "duplicate or reserved module #{key}")

        Map.put(acc, key, %{tree: tree, path: path, source: source})
      end)

    imports =
      for {_, m} <- modules,
          %{kind: :import, fields: f} <- m.tree.fields.items,
          do: Imports.path(f.name)

    bundled = Map.take(Ternlo.Stdlib.sources(), imports)

    modules =
      Enum.reduce(bundled, modules, fn {key, {path, source}}, acc ->
        tree =
          cached({:parse, Ternlo.BootstrapLexer.active(), source}, fn ->
            unwrap(Ternlo.parse(source), path)
          end)

        Map.put(acc, key, %{
          path: path,
          source: source,
          tree: %{tree | fields: Map.put(tree.fields, :queries, %{})}
        })
      end)

    {_, results} =
      Map.keys(modules) |> Enum.sort() |> Enum.reduce({%{}, []}, &visit(&1, modules, [], &2))

    {:ok, Enum.reverse(results)}
  catch
    {:project, path, errors} -> {:error, path, errors}
  end

  # Short-lived, process-local compiler session. Include all imported interfaces
  # and the SQL catalog so an edit never reuses a stale dependency.
  defp cached(key, compute) do
    key = {__MODULE__, key}

    case Process.get(key) do
      nil ->
        value = compute.()
        keys = Process.get({__MODULE__, :recent}, [])
        if length(keys) >= 48, do: Process.delete(List.last(keys))
        Process.put({__MODULE__, :recent}, [key | Enum.take(keys, 47)])
        Process.put(key, value)
        value

      value ->
        value
    end
  end

  defp visit(name, modules, stack, {apis, acc} = state) do
    if Map.has_key?(apis, name) do
      state
    else
      %{tree: tree, path: path, source: source} = modules[name]
      if name in stack, do: error(path, tree, "import cycle through #{name}")

      imports =
        for %{kind: :import, fields: f} <- tree.fields.items,
            dep = Imports.path(f.name),
            Map.has_key?(modules, dep),
            do: dep

      {apis, acc} = Enum.reduce(imports, {apis, acc}, &visit(&1, modules, [name | stack], &2))
      direct = Map.take(apis, imports)

      closure =
        Enum.reduce(Map.values(direct), direct, fn {_, deps}, all -> Map.merge(all, deps) end)

      interfaces = Map.new(closure, fn {k, {api, _}} -> {k, api} end)

      checked =
        cached({:check, source, tree.fields.queries, interfaces}, fn ->
          unwrap(Checker.check(tree, source, interfaces), path)
        end)

      entry = %{checked: checked, path: path, source: source}
      {Map.put(apis, name, {Imports.interface(checked), closure}), [entry | acc]}
    end
  end

  def compile(entries, mode \\ :build, opts \\ []) do
    jobs = Keyword.get(opts, :jobs, 4)
    cache = Keyword.get(opts, :cache)
    worker = Keyword.get(opts, :worker)
    unless jobs in 1..16, do: Mix.raise("jobs must be 1 through 16")

    entries
    |> Task.async_stream(&emit_entry(&1, mode, cache, worker),
      max_concurrency: jobs,
      ordered: true,
      timeout: :infinity
    )
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, {:ok, a}}, {:ok, acc} -> {:cont, {:ok, [a | acc]}}
      {:ok, {:error, _, _} = e}, _ -> {:halt, e}
      {:exit, reason}, _ -> exit(reason)
    end)
    |> case do
      {:ok, artifacts} -> {:ok, Enum.reverse(artifacts)}
      e -> e
    end
  end

  defp emit_entry(%{checked: checked, path: path, source: source}, mode, cache, worker) do
    ir = unwrap(IR.lower(checked, source), path)

    ir =
      if mode == :test or match?({:debug, _}, mode) do
        %{
          ir
          | functions: Enum.map(ir.functions, fn f -> %{f | public: f.public or f.test} end)
        }
      else
        ir
      end

    ir =
      case mode do
        {:debug, breaks} ->
          lines = Map.get(breaks, Path.expand(path), [])

          %{
            ir
            | functions:
                Enum.map(ir.functions, fn f ->
                  if f.line in lines, do: Map.put(f, :breakpoint, Path.expand(path)), else: f
                end)
          }

        _ ->
          ir
      end

    {:ok, unwrap(Ternlo.emit(ir, source, cache, worker), path)}
  catch
    {:project, path, errors} -> {:error, path, errors}
  end

  defp unwrap({:ok, v}, _), do: v
  defp unwrap({:error, ds}, path), do: throw({:project, path, ds})

  defp error(path, tree, msg),
    do: unwrap({:error, [Diagnostic.new(hd(tree.fields.name), "E4003", msg)]}, path)
end
