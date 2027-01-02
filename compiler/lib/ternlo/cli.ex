defmodule Ternlo.CLI do
  @moduledoc false
  def check(path), do: elem(checked_plan(path), 0)

  def build_plan(path, queries \\ nil, opts \\ []) do
    {entries, plan} = checked_plan(path, queries)
    {Ternlo.Project.compile(entries, :build, opts) |> unwrap(), plan}
  end

  defp checked_plan(path, queries \\ nil) do
    if Ternlo.Ecosystem.active?(path) do
      plan = Ternlo.Ecosystem.verify(path)
      {plan.entries, plan}
    else
      standalone(path, queries)
    end
  end

  defp standalone(path, queries) do
    web = File.regular?(Path.join(path, "web.json"))
    queries = queries || if(web, do: load_queries(path), else: %{})
    plan = if File.exists?(Path.join(path, "project.toml")), do: Ternlo.Packages.verify(path)

    if web and not is_nil(plan),
      do: Mix.raise("S9002 web releases do not yet support package workers")

    path = if web || plan, do: Path.join(path, "src"), else: path
    files = if File.dir?(path), do: Path.wildcard(Path.join(path, "**/*.ternlo")), else: [path]
    if files == [], do: Mix.raise("no .ternlo files in #{path}")
    sources = Map.new(files, &{&1, source(&1)})
    entries = Ternlo.Project.check(sources, queries) |> unwrap(sources)

    if Enum.any?(
         entries,
         &String.starts_with?(Ternlo.Checker.Imports.name(&1.checked.tree), "pkg.")
       ),
       do: Mix.raise("K6001 isolated package in host sources")

    {entries, plan}
  end

  def load_queries(path) do
    Ternlo.SQL.load(path)["queries"]
  rescue
    e in [
      MatchError,
      ErlangError,
      Protocol.UndefinedError,
      FunctionClauseError,
      KeyError,
      BadMapError,
      ArgumentError
    ] ->
      if Process.get({__MODULE__, :capture}),
        do: Mix.raise("invalid SQL configuration"),
        else: reraise(e, __STACKTRACE__)
  end

  def compile(path, mode \\ :build), do: check(path) |> Ternlo.Project.compile(mode) |> unwrap()
  defp unwrap(result, sources \\ %{})
  defp unwrap({:ok, result}, _), do: result

  defp unwrap({:error, path, ds}, sources) do
    errors(ds, path, sources[path])
    Mix.raise("Ternlo compilation failed")
  end

  def source(path) do
    read =
      File.open(path, [:read, :binary], fn file ->
        IO.binread(file, Ternlo.Lexer.max_bytes() + 1)
      end)

    case read do
      {:ok, :eof} -> ""
      {:ok, data} when is_binary(data) -> data
      {:ok, {:error, reason}} -> Mix.raise("#{path} #{:file.format_error(reason)}")
      {:error, reason} -> Mix.raise("#{path} #{:file.format_error(reason)}")
    end
  end

  def info(message) do
    if Process.whereis(Mix.State), do: Mix.shell().info(message), else: IO.puts(message)
  end

  # Package verification also reports diagnostics here, before raising Mix.Error.
  # Scope capture to this caller and restore normal rendering on every exit.
  def check_result(path) do
    key = {__MODULE__, :capture}
    previous = Process.put(key, true)

    try do
      {:ok, check(path)}
    catch
      {:check_errors, file, ds, source} -> {:error, file, ds, source}
    after
      if previous, do: Process.put(key, previous), else: Process.delete(key)
    end
  end

  def errors(errors, path, source \\ nil) do
    if Process.get({__MODULE__, :capture}), do: throw({:check_errors, path, errors, source})

    Enum.each(errors, fn diagnostic ->
      message = Ternlo.Diagnostic.render(diagnostic, path)

      if Process.whereis(Mix.State),
        do: Mix.shell().error(message),
        else: IO.puts(:stderr, message)
    end)
  end
end
