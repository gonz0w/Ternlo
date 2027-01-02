# Only the trusted measurement script runs. The corpus remains binary data.
[mode, count, corpus, pins, selection] = System.argv()
Code.ensure_loaded!(Ternlo.Lexer)

run = fn lexer ->
  case mode do
    "startup" ->
      IO.puts("ready")

    "versions" ->
      otp =
        Path.join([
          List.to_string(:code.root_dir()),
          "releases",
          System.otp_release(),
          "OTP_VERSION"
        ])

      IO.puts(
        JSON.encode!(%{
          otp: String.trim(File.read!(otp)),
          erts: List.to_string(:erlang.system_info(:version)),
          elixir: System.version(),
          mix: to_string(Application.spec(:mix, :vsn))
        })
      )

    "lex" ->
      expected =
        Map.new(File.stream!(pins), fn line ->
          [id, _, output] = String.split(line)
          {id, output}
        end)

      sources =
        for id <- ~w(decoder collections audit) do
          source = File.read!(Path.join(corpus, id <> ".ternlo"))
          {:ok, _} = result = lexer.scan(source)
          encoded = :erlang.term_to_binary(result, [:deterministic, {:minor_version, 2}])
          hash = Base.encode16(:crypto.hash(:sha256, encoded), case: :lower)
          ^hash = Map.fetch!(expected, id)
          {source, result}
        end

      scan = fn ->
        Enum.map(sources, fn {source, _} -> lexer.scan(source) end)
      end

      baseline = Enum.map(sources, &elem(&1, 1))
      ^baseline = scan.()

      if count == "0" do
        IO.puts("verified")
      else
        rounds = String.to_integer(count)
        start = System.monotonic_time(:nanosecond)
        last = Enum.reduce(1..rounds, nil, fn _, _ -> scan.() end)
        elapsed = System.monotonic_time(:nanosecond) - start
        ^baseline = last
        IO.puts(elapsed)
      end
  end
end

case selection do
  "elixir" ->
    run.(Ternlo.Lexer)

  "ternlo" ->
    adapter = Ternlo.BootstrapLexer

    adapter.with_lexer("ternlo", fn ->
      true = is_port(adapter.active())
      run.(adapter)
    end)
end
