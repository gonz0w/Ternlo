# Run with mix run ops/compiler_bench.exs from compiler/.
alias Ternlo.{Artifacts, BuildCache}
root = Path.expand("../examples/rest-packages")

dir =
  Path.expand("_build/m12/bench-#{System.unique_integer([:positive])}-#{System.system_time()}")

reference = Artifacts.files(root, nil, jobs: 1)

try do
  samples =
    for n <- 1..3 do
      for {label, jobs, folder} <- [
            {"serial", 1, "serial"},
            {"parallel", 4, "parallel"},
            {"warm", 4, "parallel"}
          ],
          into: %{} do
        cache = BuildCache.open(Path.join(dir, "#{n}-#{folder}"))
        {us, result} = :timer.tc(fn -> Artifacts.files(root, nil, jobs: jobs, cache: cache) end)
        if result != reference, do: raise("artifact mismatch")
        {label, Map.put(BuildCache.stats(cache), :ms, us / 1000)}
      end
    end

  results =
    for label <- ~w(serial parallel warm), into: %{} do
      times = Enum.map(samples, & &1[label].ms)

      {label,
       %{
         median_ms: Enum.at(Enum.sort(times), 1),
         runs_ms: times,
         hits: hd(samples)[label].hits,
         misses: hd(samples)[label].misses
       }}
    end

  IO.puts(JSON.encode!(results))
  File.write!("_build/m12/compiler.json", JSON.encode!(results) <> "\n")
after
  File.rm_rf!(dir)
end
