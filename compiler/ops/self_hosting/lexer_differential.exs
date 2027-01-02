defmodule Ternlo.LexerDifferential do
  @moduledoc "Test-only comparison at the physical lexer boundary, before layout."
  alias Ternlo.Lexer

  @manifest Path.join(__DIR__, "lexer.sha256")
  @positions [:start, :stop, :line, :column]
  @token [:kind, :text] ++ @positions
  @diagnostic [:code, :message] ++ @positions

  def origin, do: %{line: 1, column: 1, start: 0, stop: 0}

  defp corpus do
    files = [
      {"decoder", "../../../examples/sensors/src/wire.ternlo"},
      {"collections", "../../../examples/core/src/collections.ternlo"},
      {"audit", "../../test/self_hosting/capabilities.ternlo"}
    ]

    real = for {id, path} <- files, do: {id, File.read!(Path.expand(path, __DIR__))}

    cases = [
      {"empty", ""},
      {"trivia", "/// doc\r\n// é\n\t\"e\u0301🐦\" x"},
      {"operators", "..= .. => -> |> || && == != <= >= (){}[],.:@+-*/%!?=<>|"},
      {"numbers", "0 1_000 1ms 42s 0.5 3.14d"},
      {"strings", ~S|r"raw" "hi {name}"|},
      {"multiline", "\"\"\"\n  hello\n  \"\"\""},
      {"truncated", <<32, 195>>},
      {"bad-comment", <<"// ", 255>>},
      {"bad-string", <<34, 255, 34>>},
      {"bad-interpolation", <<34, 123, 255, 125, 34>>},
      {"earlier-error", <<36, 255>>},
      {"bad-number", "1__2"},
      {"bad-escape", ~S|"\q"|},
      {"unterminated", ~S|r"unfinished|},
      {"bytes-at", :binary.copy(" ", 1_048_576)},
      {"bytes-over", :binary.copy(" ", 1_048_577)},
      {"tokens-at", :binary.copy("+", 100_000)},
      {"tokens-over", :binary.copy("+", 100_001)},
      {"tokens-trailing-space", :binary.copy("+", 100_000) <> " "},
      {"depth-at", :binary.copy("(", 128) <> :binary.copy(")", 128)},
      {"depth-over", :binary.copy("(", 129)}
    ]

    offset = %{start: 40, stop: 40, line: 7, column: 5}

    Enum.map(cases ++ real, fn {id, src} -> {id, src, origin()} end) ++
      [{"offset", "\"é\"\r\nname", offset}, {"offset-error", "\"é\"$", offset}]
  end

  # Freeze both sides of the reference call. Never regenerate these in verify!.
  defp digest(value) do
    bytes = :erlang.term_to_binary(value, [:deterministic, {:minor_version, 2}])
    Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
  end

  def pin(id, src, loc) do
    %{id: id, input: digest({src, loc}), output: digest(Lexer.scan(src, loc))}
  end

  def manifest do
    for {id, src, loc} <- corpus(), into: "" do
      p = pin(id, src, loc)
      "#{id} #{p.input} #{p.output}\n"
    end
  end

  def verify!(candidate) do
    pins =
      for line <- File.stream!(@manifest) do
        [id, input, output] = String.split(line)
        %{id: id, input: input, output: output}
      end

    cases = corpus()
    ids = Enum.map(pins, & &1.id)

    unless ids == Enum.map(cases, &elem(&1, 0)) and ids == Enum.uniq(ids) and ids != [],
      do: raise("fixture inventory changed")

    Enum.zip_with(pins, cases, fn pin, {_, src, loc} ->
      check!(pin, src, loc, candidate)
    end)

    :ok
  end

  def check!(pin, src, loc, candidate) do
    if pin.input != digest({src, loc}), do: raise("#{pin.id} fixture changed")
    expected = Lexer.scan(src, loc)
    if pin.output != digest(expected), do: raise("#{pin.id} reference changed")

    case {expected, candidate.(src, loc)} do
      {{:ok, a}, {:ok, b}} -> compare_tokens!(pin.id, a, b)
      {{:error, a}, {:error, b}} -> compare(pin.id, "diagnostic", @diagnostic, a, b, 0)
      _ -> raise "#{pin.id} outcome mismatch"
    end
  end

  def compare_tokens!(id, expected, actual), do: compare(id, "token", @token, expected, actual, 0)

  defp compare(_, _, _, [], [], _), do: :ok

  defp compare(id, tag, fields, [a | xs], [a | ys], i),
    do: compare(id, tag, fields, xs, ys, i + 1)

  defp compare(id, tag, fields, expected, actual, i) do
    field =
      case {expected, actual} do
        {[], [_ | _]} ->
          :extra

        {[_ | _], []} ->
          :missing

        {[a | _], [b | _]} when is_map(b) ->
          Enum.find(fields, :shape, fn key -> Map.fetch(a, key) !== Map.fetch(b, key) end)

        _ ->
          :shape
      end

    raise "#{id} #{tag}[#{i}].#{field} mismatch"
  end
end
