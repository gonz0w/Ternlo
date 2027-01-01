# Trusted fixed fixtures only. Elixir loads compiled modules in this disposable VM.
[source, out] = System.argv()
2 = System.schedulers_online()
Code.compiler_options(ignore_module_conflict: true)
IO.puts("ready")

Enum.reduce_while(1..7, :ok, fn n, :ok ->
  case IO.read(:stdio, :line) do
    "build\n" when n <= 6 ->
      {[{mod, beam}], []} = Code.with_diagnostics(fn -> Code.compile_file(source) end)
      File.write!(Path.join(out, Atom.to_string(mod) <> ".beam"), beam)
      IO.puts("ok")
      {:cont, :ok}

    "quit\n" ->
      {:halt, :ok}

    _ ->
      System.halt(1)
  end
end)
