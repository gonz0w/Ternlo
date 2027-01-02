defmodule Ternlo.BootstrapLexer do
  @moduledoc false
  alias Ternlo.{Backend, Diagnostic, Lexer, Project, Token}

  # The compiler checkout is trusted, never the caller's project or output cache.
  @root Path.expand("../../ops/self_hosting", __DIR__)
  @pins [
    {"literals", "b85db05e9c4a9b5a440ac089cd6d169c5dc26e6fe818f806f372fa46c5887b14"},
    {"scanner", "09387463ced1e14fa496d2879053a9beabee09d485d6fdecda40c2b323c63ea6"},
    {"spans", "87b7acafd61df2c94717d6d7f044a72725a4e45a7253a2259e5267608d7fe750"},
    {"utf8", "aabc478fcb01fbf4f9e6c10114fb0ec9e199afdb33eb31d38c169b214a3bb769"},
    {"words", "fc87d1904894356eed257a6265c54bc941e8dcee65e9de6aea55bd0a6c5678a4"}
  ]
  @frontend [
    {"frontend/layout", "ec4c12e94fa782650dc9bd6db99492147105cdf8363b218e336fb9634b8a6933"},
    {"frontend/declarations", "65e25d27ce7f90de359e450a0cbf2e6b63c0db69b59e66d9c389d0ff0f1539d3"}
  ]
  @kinds Map.new(
           ~w(eof newline doc comment raw string multi interpolated type wildcard keyword name decimal float int duration symbol)a,
           &{Atom.to_string(&1), &1}
         )

  def active do
    port = Process.get(__MODULE__)
    if port && is_nil(Port.info(port)), do: fail()
    port
  end

  def frontend?, do: Process.get({__MODULE__, :frontend}, false) and is_port(active())

  def with_frontend("elixir", fun), do: with_lexer("elixir", fun)

  def with_frontend("ternlo", fun) do
    if active(), do: fail()
    Process.put({__MODULE__, :frontend}, true)

    try do
      isolated(fun)
    after
      Process.delete({__MODULE__, :frontend})
    end
  end

  def with_frontend(_, _), do: Mix.raise("expected --frontend elixir or --frontend ternlo")

  def request(message) do
    unless frontend?(), do: fail()
    bytes = :erlang.term_to_binary(message)
    if byte_size(bytes) > 16_777_216, do: fail()
    active() |> exchange(bytes) |> :erlang.binary_to_term([:safe])
  rescue
    ArgumentError -> fail()
  end

  def with_lexer(mode, fun) do
    if active(), do: fail()

    case mode do
      "elixir" -> fun.()
      "ternlo" -> isolated(fun)
      _ -> Mix.raise("expected --lexer elixir or --lexer ternlo")
    end
  end

  defp beams do
    pins = if Process.get({__MODULE__, :frontend}), do: @pins ++ @frontend, else: @pins

    sources =
      Map.new(pins, fn {name, digest} ->
        file = name <> ".ternlo"
        path = Path.join(@root, file)
        {:ok, %{type: :regular, size: n}} = File.lstat(path)
        true = n <= 1_048_576
        bytes = File.read!(path)
        ^digest = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
        {file, bytes}
      end)

    {:ok, entries} = Project.check(sources)
    {:ok, modules} = Project.compile(entries)
    index = Map.new(modules, &{&1.name, &1.beam})

    for {name, _} <- pins do
      key =
        if String.contains?(name, "/"), do: String.replace(name, "/", "."), else: "lexer." <> name

      Map.fetch!(index, key)
    end
  rescue
    _ -> fail()
  end

  defp isolated(fun) do
    # Stage zero completes before activating any generated scanner.
    data = :erlang.term_to_binary(beams())
    script = Application.app_dir(:ternlo, "priv/scanner.escript")
    launcher = System.find_executable("escript") || fail()

    port =
      Port.open({:spawn_executable, launcher}, [
        :binary,
        :exit_status,
        :use_stdio,
        {:packet, 4},
        args: [script],
        cd: Path.dirname(script),
        env: Enum.map(Backend.clean_env(), fn {k, nil} -> {String.to_charlist(k), false} end)
      ])

    try do
      unless exchange(port, data) == "ready", do: fail()
      Process.put(__MODULE__, port)
      result = fun.()
      send_packet(port, "quit")

      receive do
        {^port, {:exit_status, 0}} -> result
        {^port, {:exit_status, _}} -> fail()
      after
        5000 -> fail()
      end
    after
      Process.delete(__MODULE__)
      if Port.info(port), do: Port.close(port)
    end
  end

  defp send_packet(port, bytes) do
    Port.command(port, bytes)
  rescue
    ArgumentError -> fail()
  end

  defp exchange(port, bytes) do
    send_packet(port, bytes)

    receive do
      {^port, {:data, reply}} when byte_size(reply) <= 16_777_216 -> reply
      {^port, _} -> fail()
    after
      30_000 -> fail()
    end
  end

  def scan(source, origin \\ %{start: 0, stop: 0, line: 1, column: 1}) do
    case active() do
      nil ->
        Lexer.scan(source, origin)

      port ->
        # One byte past the cap is enough for the scanner's size diagnostic.
        prefix = binary_part(source, 0, min(byte_size(source), Lexer.max_bytes() + 1))

        request =
          :erlang.term_to_binary({prefix, origin.start, origin.stop, origin.line, origin.column})

        decode(exchange(port, request), prefix, origin.start)
    end
  end

  defp decode(reply, source, base) do
    case :erlang.binary_to_term(reply, [:safe]) do
      {:error, {:Problem, code, msg, i, j, line, col}} ->
        {:error,
         [%Diagnostic{code: code, message: msg, start: i, stop: j, line: line, column: col}]}

      {:ok, rows} ->
        tokens =
          Enum.map(rows, fn {kind, i, j, line, col} ->
            true = i >= base and j >= i
            text = binary_part(source, i - base, j - i)
            true = String.valid?(text)

            %Token{
              kind: Map.fetch!(@kinds, kind),
              text: text,
              start: i,
              stop: j,
              line: line,
              column: col
            }
          end)

        %Token{kind: :eof, start: n, stop: n} = List.last(tokens)
        true = n == base + byte_size(source)
        {:ok, tokens}
    end
  rescue
    _ -> fail()
  end

  defp fail do
    if Process.get({__MODULE__, :frontend}), do: raise(Ternlo.FrontendError)
    Mix.raise("B1003 Ternlo lexer unavailable or failed. Rebuild explicitly with --lexer elixir.")
  end
end
