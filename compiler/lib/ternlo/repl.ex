defmodule Ternlo.REPL do
  @moduledoc "Interactive pure expressions compiled by Ternlo and evaluated on a disposable OTP VM."
  alias Ternlo.{Project, Workspace}
  alias Ternlo.Checker.Types

  @runner """
  Parent=self(),
  {Pid,Ref}=spawn_opt(fun()->
    Value='ternlo_session':evaluate(),
    Parent!{value,io_lib:format("~0tP",[Value,24],[{chars_limit,4096}])}
  end,[monitor,{max_heap_size,\#{size=>2000000,kill=>true,error_logger=>false}}]),
  receive
    {value,S}->io:format("~ts~n",[S]), halt(0);
    {'DOWN',Ref,_,_,_}->io:format("Evaluation failed~n"), halt(1)
  after 3000 -> exit(Pid,kill),io:format("Evaluation timed out~n"),halt(1)
  end.
  """

  def start(root) do
    base = if root, do: Workspace.sources(root), else: %{}
    queries = if root, do: Workspace.queries(root), else: %{}
    IO.puts("Ternlo • OTP #{System.otp_release()} • :help for commands")
    loop(%{sources: base, queries: queries, imports: [], bindings: []})
  end

  defp loop(state) do
    case IO.gets("ternlo> ") do
      :eof ->
        :ok

      line ->
        input = if String.trim(line) == ":{", do: multiline([]), else: String.trim(line)

        case step(input, state) do
          :quit ->
            :ok

          {text, next} ->
            IO.puts(text)
            loop(next)
        end
    end
  end

  defp multiline(acc) do
    case IO.gets("     .. ") do
      :eof ->
        ""

      line ->
        if String.trim(line) == ":}",
          do: Enum.reverse(acc) |> Enum.join() |> String.trim(),
          else: multiline([line | acc])
    end
  end

  def step(":quit", _), do: :quit
  def step(":q", _), do: :quit

  def step(":help", s),
    do:
      {"import module as alias • let name = expr • :type expr • :modules • :{ ... :} • :reset • :quit",
       s}

  def step(":reset", s), do: {"Session cleared", %{s | imports: [], bindings: []}}

  def step(":modules", s) do
    names =
      for {_, src} <- s.sources,
          {:ok, tree} <- [Ternlo.parse(src)],
          do: Ternlo.Checker.Imports.name(tree)

    {Enum.sort(names) |> Enum.join("\n"), s}
  end

  def step("", s), do: {"", s}

  def step(line, s) do
    {candidate, expr, mode} =
      cond do
        String.starts_with?(line, "import ") ->
          {%{s | imports: s.imports ++ [line]}, "()", :import}

        String.starts_with?(line, ":type ") ->
          {s, String.replace_prefix(line, ":type ", ""), :type}

        String.starts_with?(line, "let ") ->
          case Regex.run(~r/\Alet\s+([a-z][A-Za-z0-9_]*)\b/, line) do
            [_, name] -> {%{s | bindings: s.bindings ++ [line]}, name, :eval}
            _ -> throw("Use let name = expression")
          end

        true ->
          {s, line, :eval}
      end

    src =
      Enum.join(
        ["module ternlo_session"] ++
          candidate.imports ++ ["pure fn evaluate() {"] ++ candidate.bindings ++ [expr, "}"],
        "\n"
      )

    sources = Map.put(s.sources, "<repl>", src)

    with {:ok, entries} <- Project.check(sources, s.queries) do
      session = Enum.find(entries, &(&1.path == "<repl>"))

      case session.checked.tree.fields.items do
        [%{kind: :function, fields: %{name: %{text: "evaluate"}, pure: true, params: []}} = item] ->
          t = session.checked.functions["evaluate"].result

          case mode do
            :import ->
              {"Imported", candidate}

            :type ->
              {Types.show(t), s}

            :eval ->
              if hidden?(t, session.checked.table, []),
                do:
                  throw("Value has a private representation. Use :type or an exported accessor.")

              entry =
                put_in(session.checked.tree.fields.items, [put_in(item.fields.public, true)])

              entries = Enum.map(entries, fn e -> if e.path == "<repl>", do: entry, else: e end)

              case Project.compile(entries) do
                {:ok, modules} ->
                  case Ternlo.VM.execute(modules, [], @runner) do
                    {text, 0} -> {String.trim(text) <> " : " <> Types.show(t), candidate}
                    {text, _} -> {String.trim(text), s}
                  end

                err ->
                  diagnostic(err, s)
              end
          end

        _ ->
          {"Expected a pure expression or binding", s}
      end
    else
      err -> diagnostic(err, s)
    end
  rescue
    _ -> {"Could not evaluate expression", s}
  catch
    reason when is_binary(reason) -> {reason, s}
  end

  defp diagnostic({:error, path, [d | _]}, s), do: {Ternlo.Diagnostic.render(d, path), s}
  defp hidden?({name, types}, t, seen), do: Enum.any?([name | types], &hidden?(&1, t, seen))

  defp hidden?(name, t, seen) do
    cond do
      name in seen ->
        false

      name in ~w(Secret Grants SupervisorGrant Output Deadline ReadFile Packages ReadingRepo RemoteReadings Database HttpClient) ->
        true

      name in ["fn", "pure fn"] ->
        true

      is_binary(name) and String.contains?(name, ".") and
          not (Map.has_key?(t.records, name) or Map.has_key?(t.variants, name) or
                   Map.has_key?(t.refinements, name)) ->
        true

      true ->
        fields = Map.values(Map.get(t.records, name, %{}))
        variants = Enum.flat_map(Map.get(t.variants, name, []), &elem(&1, 1))
        Enum.any?(fields ++ variants, &hidden?(&1, t, [name | seen]))
    end
  end
end
