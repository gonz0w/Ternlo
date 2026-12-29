defmodule Mix.Tasks.Ternlo.Run do
  use Mix.Task
  @shortdoc "Run a trusted Ternlo application on a clean Erlang VM"
  @requirements ["compile"]

  def run(args) do
    {opts, paths} =
      OptionParser.parse!(args,
        strict: [
          approve_lock: :string,
          worker_image: :string,
          read_file: :string,
          allow_supervisor: :boolean,
          allow_output: :boolean
        ]
      )

    unless length(paths) == 1,
      do:
        Mix.raise(
          "usage: mix ternlo.run [--allow-supervisor] [--allow-output] [--read-file FILE] [--approve-lock HASH --worker-image ID] PATH"
        )

    scopes = for {k, true} <- opts, do: String.replace_prefix(Atom.to_string(k), "allow_", "")
    input = if opts[:read_file], do: Path.expand(opts[:read_file]), else: ""
    path = hd(paths)

    {modules, plan} = Ternlo.CLI.build_plan(path)

    packages =
      if plan do
        cond do
          map_size(plan.workers) == 0 ->
            []

          opts[:approve_lock] != plan.digest ->
            Mix.raise("K6002 explicit approval of the current lock digest required")

          not Regex.match?(~r/\Asha256:[0-9a-f]{64}\z/, opts[:worker_image] || "") ->
            Mix.raise("K6002 pinned Linux worker image required")

          true ->
            {opts[:worker_image], plan.workers}
        end
      else
        []
      end

    {log, status} = Ternlo.VM.run(modules, scopes, input, packages)
    if log != "", do: IO.write(log)
    if status != 0, do: Mix.raise("Ternlo run failed")
  end
end
