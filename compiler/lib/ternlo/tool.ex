defmodule Ternlo.Tool do
  @moduledoc "Unified Ternlo developer tools."
  @compiler Path.expand("../..", __DIR__)
  @tasks %{
    "check" => Mix.Tasks.Ternlo.Check,
    "build" => Mix.Tasks.Ternlo.Build,
    "test" => Mix.Tasks.Ternlo.Test,
    "run" => Mix.Tasks.Ternlo.Run,
    "parse" => Mix.Tasks.Ternlo.Parse,
    "release" => Mix.Tasks.Ternlo.Release,
    "verify" => Mix.Tasks.Ternlo.Verify,
    "lock" => Mix.Tasks.Ternlo.Lock
  }

  @help """
  Ternlo developer tools
    ternlo check|parse [--frontend elixir|ternlo] PROJECT
    ternlo test PROJECT
    ternlo check [--frontend elixir|ternlo] --json PROJECT  (v1 diagnostics)
    ternlo query PROJECT MODULE.SYMBOL [--schema 1] [--limit N] [--snapshot ID --offset N]
    ternlo context PROJECT SUBJECT [--task inspect|change|test|diagnose] [--budget BYTES] [--cursor TOKEN]
    ternlo preview PROJECT  (v1 JSON edits on stdin)
    ternlo build [--frontend elixir|ternlo | --lexer elixir|ternlo] [--out DIR] [--cache DIR] [--jobs N] PROJECT
    ternlo plan WEB_PROJECT PLAN_SOURCE
    ternlo profile PROJECT
    ternlo verify PROJECT DIR
    ternlo compat OLD_EBIN NEW_EBIN
    ternlo run [--allow-output --allow-supervisor] PROJECT
    ternlo run --release DIR --state DIR [--port N] [--probe] PROJECT
    ternlo release [--verify] PROJECT DIR
    ternlo format [--frontend elixir|ternlo] [--check] PATH
    ternlo docs [--out DIR] PROJECT
    ternlo repl [PROJECT]
    ternlo pkg help
    ternlo debug PROJECT\n    ternlo lsp [--frontend elixir|ternlo]
    ternlo explain CODE
    ternlo new [--template app|lib|rest|workspace] DIR
    ternlo generate module|test MODULE [PROJECT]
  """

  def main([cwd | args]) do
    File.cd!(cwd)

    case command(args) do
      {:exit_status, status} -> System.halt(status)
      _ -> :ok
    end
  rescue
    e in [Ternlo.FrontendError, Mix.Error, File.Error, OptionParser.ParseError, ArgumentError] ->
      IO.puts(:stderr, Exception.message(e))
      System.halt(1)
  end

  defp command([]), do: IO.puts(@help)
  defp command([x]) when x in ["help", "--help", "-h"], do: IO.puts(@help)

  defp command(["--version"]),
    do: IO.puts("Ternlo #{Application.spec(:ternlo, :vsn)} • OTP #{System.otp_release()}")

  defp command(["check", "--frontend", mode, "--json", path]),
    do: respond(Ternlo.CheckReport.check(path, mode))

  # Build selects inside its task so artifacts are published only after worker exit.
  defp command([task, "--frontend", mode | args]) when task in ~w(check parse format lsp) do
    if "--frontend" in args, do: Mix.raise("specify --frontend only once")
    Ternlo.BootstrapLexer.with_frontend(mode, fn -> command([task | args]) end)
  end

  defp command(["check", "--json", path]), do: respond(Ternlo.CheckReport.check(path))

  defp command(["preview", project]), do: respond(Ternlo.Preview.read(project))

  defp command(["context", project, subject | args]) do
    case OptionParser.parse(args, strict: [task: :string, budget: :integer, cursor: :string]) do
      {opts, [], []} -> respond(Ternlo.Context.fetch(project, subject, opts))
      _ -> respond(Ternlo.Analysis.error("invalid_options"))
    end
  end

  defp command(["query", project, symbol | args]) do
    {opts, rest, bad} =
      OptionParser.parse(args,
        strict: [schema: :integer, snapshot: :string, offset: :integer, limit: :integer]
      )

    if rest == [] and bad == [] do
      respond(Ternlo.Analysis.query(project, symbol, opts))
    else
      respond(Ternlo.Analysis.error("invalid_options"))
    end
  end

  defp command(["plan", project, source]), do: IO.puts(Ternlo.Planner.plan(project, source))
  defp command(["profile", root]), do: IO.puts(Ternlo.Planner.profile(root))
  defp command(["pkg" | args]), do: Ternlo.PackageCLI.run(args)

  defp command(["compat", old, new]),
    do: IO.puts("Compatible public manifests for #{Ternlo.Compatibility.check(old, new)} modules")

  defp command(["debug", root]), do: Ternlo.Debug.run(Path.expand(root))
  defp command(["lsp"]), do: Ternlo.LSP.run()
  defp command(["repl"]), do: Ternlo.REPL.start(nil)
  defp command(["repl", root]), do: Ternlo.REPL.start(Path.expand(root))
  defp command(["format", "--check", p]), do: Ternlo.Formatter.run(p, true)
  defp command(["format", p]), do: Ternlo.Formatter.run(p, false)
  defp command(["docs", p]), do: Ternlo.Docs.generate(Path.expand(p), Path.join(p, "_build/docs"))
  defp command(["docs", "--out", out, p]), do: Ternlo.Docs.generate(Path.expand(p), out)
  defp command(["explain", code]), do: IO.puts(Ternlo.Help.explain(code))
  defp command(["new", path]), do: new("app", path)
  defp command(["new", "--template", type, path]), do: new(type, path)
  defp command(["generate", kind, name]), do: generate(kind, name, ".")
  defp command(["generate", kind, name, root]), do: generate(kind, name, root)

  defp command(["run", "--release", dir | args]) do
    {opts, paths} =
      OptionParser.parse!(args, strict: [probe: :boolean, port: :integer, state: :string])

    unless length(paths) == 1 and is_binary(opts[:state]), do: Mix.raise(@help)
    @tasks["release"].run(["--verify", hd(paths), dir])
    mode = if opts[:probe], do: "probe", else: "serve"

    {_, code} =
      System.cmd(
        Path.expand("bin/service", dir),
        [mode, Path.expand(opts[:state]), to_string(opts[:port] || 19443)],
        into: IO.stream()
      )

    if code != 0, do: System.halt(code)
  end

  defp command([task | args]) when is_map_key(@tasks, task) do
    args = if args == [] and task in ["check", "test", "build", "run"], do: ["."], else: args
    @tasks[task].run(args)
  end

  defp command(_), do: Mix.raise(@help)

  defp respond({status, report}) do
    IO.puts(JSON.encode!(report))
    {:exit_status, status}
  end

  defp new(template, path) when template in ~w(app lib rest workspace) do
    File.mkdir_p!(Path.dirname(Path.expand(path)))
    File.mkdir!(path)
    root = Path.join(path, "src")
    File.mkdir!(root)

    case template do
      "workspace" ->
        from = Path.join(@compiler, "../examples/rest-packages")

        for part <- ~w(src sql web.json ternlo.json packages),
            do: File.cp_r!(Path.join(from, part), Path.join(path, part))

        Ternlo.PackageCLI.run(["resolve", path])
        IO.puts("Review the lock, then use ternlo pkg approve with its SHA-256.")

      "rest" ->
        from = Path.join(@compiler, "../examples/rest")

        for part <- ~w(src sql web.json),
            do: File.cp_r!(Path.join(from, part), Path.join(path, part))

      "lib" ->
        generate("module", "sample", path)
        generate("test", "sample_test", path)

      "app" ->
        File.write!(
          Path.join(root, "main.ternlo"),
          """
          module main
          import std.assert

          /// Run the application with the output grant.
          pub fn main(grants: Grants) -> Unit ! CallError {
              grants.output.line("Hello from Ternlo")?
          }

          @test
          fn arithmetic() {
              assert.equal(6 * 7, 42)
          }
          """,
          [:exclusive]
        )
    end

    IO.puts("Created #{template} project in #{path}")
  end

  defp new(_, _), do: Mix.raise(@help)

  defp generate(kind, name, root) when kind in ~w(module test) do
    parts = String.split(name, ".")
    unless Enum.all?(parts, &Ternlo.Workspace.valid_name?/1), do: Mix.raise("Invalid module name")
    file = Path.join([root, "src" | parts]) <> ".ternlo"

    body =
      if kind == "module" do
        """
        module #{name}

        /// Return a value unchanged.
        pub pure fn identity<T>(value: T) -> T {
            value
        }
        """
      else
        """
        module #{name}
        import std.assert

        @test
        fn example() {
            assert.equal(1 + 1, 2)
        }
        """
      end

    File.mkdir_p!(Path.dirname(file))
    File.write!(file, body, [:exclusive])
    IO.puts("Created #{file}")
  end

  defp generate(_, _, _), do: Mix.raise(@help)
end

defmodule Ternlo.Help do
  @guides %{
    "E1001" => "Type mismatch. Check the expected type and the types of each argument.",
    "E1002" => "Name already bound. Pick a distinct name in this scope.",
    "E1003" => "Check the required arguments, named optional arguments and record fields.",
    "E1004" => "Unknown symbol. Check spelling, imports and public visibility.",
    "E1006" => "Add an explicit type annotation to resolve an ambiguous value.",
    "E2001" =>
      "A pure function cannot perform effects. Pass data into pure code and keep effects in an ordinary handler.",
    "E2041" =>
      "A match is incomplete. Cover every constructor with an unguarded arm. For open values include a fallback.",
    "E2042" => "An earlier arm already covers this case. Narrow or reorder the patterns.",
    "E3001" =>
      "A Result remains unhandled. Match Ok and Err or propagate the error with ? in a compatible fallible function.",
    "E3002" => "Use ? inside a fallible function or explicitly match both outcomes.",
    "E4001" => "Check the module path and include the project's source directory.",
    "E5005" => "Remove live handles or secrets before crossing an actor boundary.",
    "E9001" => "Check the named SQL file and open the project root containing web.json."
  }
  def explain(code),
    do:
      code <>
        " — " <>
        Map.get(@guides, code, "Check the diagnostic location and the surrounding declaration.")
end
