defmodule Mix.Tasks.Ternlo.Build do
  use Mix.Task
  @shortdoc "Build checked Ternlo sources as standalone BEAM files"
  @requirements ["compile"]

  def run(args), do: build(args, nil)

  def build(args, worker) do
    {options, paths} =
      OptionParser.parse!(args, strict: [out: :string, cache: :string, jobs: :integer])

    if length(paths) != 1,
      do: Mix.raise("usage: ternlo build [--out DIR] [--cache DIR] [--jobs N] PATH")

    dir = options[:out] || "_build/ternlo"
    cache = if options[:cache], do: Ternlo.BuildCache.open(options[:cache])

    {us, files} =
      :timer.tc(fn ->
        Ternlo.Artifacts.files(hd(paths), nil,
          cache: cache,
          worker: worker,
          jobs: if(worker, do: 1, else: options[:jobs] || 4)
        )
      end)

    if cache do
      %{hits: h, misses: m} = Ternlo.BuildCache.stats(cache)
      Ternlo.CLI.info("Compilation #{us} us, #{h} cache hits, #{m} misses")
    end

    File.mkdir_p!(dir)

    for {name, bytes} <- files do
      file = Path.join(dir, name)

      if match?({:ok, %{type: t}} when t != :regular, File.lstat(file)),
        do: Mix.raise("invalid artifact destination")

      File.write!(file, bytes)
      Ternlo.CLI.info("Built #{file} (#{byte_size(bytes)} bytes)")
    end
  end
end
