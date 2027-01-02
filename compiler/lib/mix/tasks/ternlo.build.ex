defmodule Mix.Tasks.Ternlo.Build do
  use Mix.Task
  @shortdoc "Build checked Ternlo sources as standalone BEAM files"
  @requirements ["compile"]

  def run(args), do: build(args, nil)

  def build(args, worker) do
    {options, paths} =
      OptionParser.parse!(args,
        strict: [
          out: :string,
          cache: :string,
          jobs: :integer,
          lexer: [:string, :keep],
          frontend: [:string, :keep]
        ]
      )

    if length(paths) != 1,
      do:
        Mix.raise(
          "usage: ternlo build [--frontend elixir|ternlo | --lexer elixir|ternlo] [--out DIR] [--cache DIR] [--jobs N] PATH"
        )

    {select, mode} =
      case {Keyword.get_values(options, :lexer), Keyword.get_values(options, :frontend)} do
        {[], []} -> {&Ternlo.BootstrapLexer.with_lexer/2, "elixir"}
        {[name], []} -> {&Ternlo.BootstrapLexer.with_lexer/2, name}
        {[], [name]} -> {&Ternlo.BootstrapLexer.with_frontend/2, name}
        {_, []} -> Mix.raise("specify --lexer only once")
        _ -> Mix.raise("choose one --frontend or --lexer option")
      end

    dir = options[:out] || "_build/ternlo"
    cache = if options[:cache], do: Ternlo.BuildCache.open(options[:cache])

    {us, files} =
      :timer.tc(fn ->
        select.(mode, fn ->
          Ternlo.Artifacts.files(hd(paths), nil,
            cache: cache,
            worker: worker,
            jobs: if(worker, do: 1, else: options[:jobs] || 4)
          )
        end)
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
