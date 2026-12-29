defmodule Ternlo.Artifacts do
  @moduledoc "Produce or independently rebuild a first-party output inventory."
  def files(path, queries \\ nil, opts \\ []) do
    {modules, plan} = Ternlo.CLI.build_plan(path, queries, opts)

    host =
      for a <- modules,
          {name, data} <- [
            {a.name <> ".beam", a.beam},
            {a.name <> ".ternlo.json", Ternlo.Metadata.encode(a.manifest) <> "\n"}
          ],
          into: %{},
          do: {name, data}

    needed =
      for a <- modules, f <- a.ir.functions, reduce: MapSet.new() do
        acc ->
          acc = if f.callback, do: MapSet.put(acc, :runtime), else: acc
          dependencies(f.body, acc)
      end

    with_runtime =
      Enum.reduce(needed, host, fn
        :discovery, acc -> Map.merge(acc, Ternlo.VM.discovery_files())
        :persistent, acc -> Map.merge(acc, Ternlo.VM.persistent_files())
        :runtime, acc -> Map.merge(acc, Ternlo.VM.runtime_files())
        :service, acc -> Map.merge(acc, Ternlo.VM.service_files())
        :parallel, acc -> Map.merge(acc, Ternlo.VM.parallel_files())
        :mature, acc -> Map.merge(acc, Ternlo.VM.mature_files())
        :cluster, acc -> Map.merge(acc, Ternlo.VM.cluster_files())
        :web, acc -> Map.merge(acc, Ternlo.VM.web_files())
        :decimal, acc -> Map.merge(acc, Ternlo.VM.decimal_files())
      end)

    if plan do
      workers = for {name, {bytes, _}} <- plan.workers, into: %{}, do: {name <> ".tlw", bytes}
      files = Map.merge(with_runtime, workers) |> Map.put("packages.lock", plan.lock)

      if Map.has_key?(plan, :data) and Map.has_key?(plan, :all) do
        Map.put(files, "ternlo.cdx.json", Ternlo.Registry.encode(Ternlo.PackageCLI.sbom(plan)))
      else
        files
      end
    else
      with_runtime
    end
  end

  def verify(path, dir) do
    expected = files(path)

    unless Enum.sort(File.ls!(dir)) == Enum.sort(Map.keys(expected)),
      do: Mix.raise("K6003 unexpected or missing artifacts")

    for {name, bytes} <- expected do
      file = Path.join(dir, name)

      unless match?(
               {:ok, %{type: :regular, size: n}} when n == byte_size(bytes),
               File.lstat(file)
             ) and
               File.read!(file) == bytes,
             do: Mix.raise("K6003 artifact mismatch #{name}")
    end

    map_size(expected)
  end

  defp dependencies(%{op: op, args: args}, acc) do
    acc =
      case {op, args} do
        {:builtin, {"std.task.parallel", _}} ->
          MapSet.put(acc, :parallel)

        {:runtime, {{kind, _}, _}} when kind in [:recover, :recover_trace, :snapshot] ->
          MapSet.put(acc, :persistent)

        {:runtime, {{kind, _}, _}} when kind in [:peer_send, :peer_ask] ->
          MapSet.put(acc, :discovery)

        {:runtime, {{:remote_ask, _}, _}} ->
          acc |> MapSet.put(:cluster) |> MapSet.put(:mature)

        {:builtin, {"std.cluster.classifier", _}} ->
          acc |> MapSet.put(:cluster) |> MapSet.put(:mature)

        {:builtin, {name, _}}
        when name in ~w(std.cluster.classifier std.task.all std.task.await std.task.retry std.assert.property std.assert.schedules std.list.take std.list.drop std.list.any std.list.all std.list.zip) ->
          MapSet.put(acc, :mature)

        {:builtin, {"std.cluster." <> _, _}} ->
          MapSet.put(acc, :cluster)

        {:builtin, {"std.decimal." <> _, _}} ->
          MapSet.put(acc, :decimal)

        {:builtin, {"std." <> name, _}} ->
          if String.starts_with?(name, ["sql.", "db.", "json.", "http."]),
            do: MapSet.put(acc, :web),
            else: acc

        {:runtime, {{kind, _}, _}} when kind in [:put_reading, :get_reading] ->
          acc |> MapSet.put(:runtime) |> MapSet.put(:service)

        {k, _} when k in [:runtime, :using] ->
          MapSet.put(acc, :runtime)

        _ ->
          acc
      end

    dependencies(args, acc)
  end

  defp dependencies(xs, acc) when is_list(xs), do: Enum.reduce(xs, acc, &dependencies/2)
  defp dependencies(x, acc) when is_tuple(x), do: dependencies(Tuple.to_list(x), acc)
  defp dependencies(_, acc), do: acc
end
