Code.require_file("lexer_differential.exs", __DIR__)

defmodule Ternlo.LayoutDifferential do
  @moduledoc "Frozen physical inputs and logical outputs from the M21 Elixir frontend."
  alias Ternlo.{Layout, Lexer, LexerDifferential}
  @manifest Path.join(__DIR__, "layout.sha256")

  defdelegate compare!(id, expected, actual), to: LexerDifferential, as: :compare_tokens!

  defp corpus do
    # Keep both sides of a possible break explicit, including negative controls.
    left = ~w({ , : = => -> |> ! && || == != <= >= + - * / % . .. ..= < > ?)
    right = ~w(} |> . else > + <)

    examples = [
      {"empty", ""},
      {"trivia", "\n/// doc\r\n// tail"},
      {"leading", "\r\n\n  name\n\n"},
      {"comment-run", "a\r\n// é\n/// doc\r\n\nb // last"},
      {"comment-continuation", "x + // tail\n/// doc\ny\n// pipe\n|> f"},
      {"paren", "f(\nx\n,\ny\n)\nz"},
      {"bracket", "[\nx\ny\n]\nz"},
      {"block", "f([{\na\nb\n}\nc\n])\nd"},
      {"nested", "{\nf(\nx\ny\n)\nz\n}\nelse {\nw\n}"},
      {"stray", ")\nx\n]\ny\n}\nz\n"},
      {"mismatched", "[a\nb)\nc\n{d\ne]\nf"},
      {"unfinished", "a\n(\nb\n{\nc\nd\n"},
      {"truncated", "module broken\nfn f(\nx:\nInt,\n"},
      {"unicode", "\"🐦\"\r\n\"e\u0301\"\n//é\nx"},
      {"literal", "\"\"\"\n  a\n  b\n  \"\"\"\nx\n\"{name}\"\ny"},
      {"left", Enum.map_join(left, "\n", &"a #{&1}\nb")},
      {"right", Enum.map_join(right, "\n", &"a\n#{&1} b")},
      {"depth", :binary.copy("(", 128) <> "x\ny" <> :binary.copy(")", 128) <> "\nz"},
      {"limit", :binary.copy("a\n", 50_000)},
      {"decoder", File.read!(Path.join(__DIR__, "../../../examples/sensors/src/wire.ternlo"))},
      {"scanner", File.read!(Path.join(__DIR__, "scanner.ternlo"))}
    ]

    offset = %{start: 40, stop: 40, line: 7, column: 5}

    for {id, src} <- examples do
      origin = if id == "unicode", do: offset, else: LexerDifferential.origin()
      {:ok, physical} = Lexer.scan(src, origin)
      {id, src, origin, physical, Layout.logical(physical)}
    end
  end

  defp hash(term) do
    data = :erlang.term_to_binary(term, [:deterministic, {:minor_version, 2}])
    Base.encode16(:crypto.hash(:sha256, data), case: :lower)
  end

  defp pins(cases) do
    for {id, src, origin, physical, logical} <- cases, into: "" do
      "#{id} #{hash({src, origin})} #{hash(physical)} #{hash(logical)}\n"
    end
  end

  def manifest, do: pins(corpus())

  def verified_cases! do
    cases = corpus()

    if File.read!(@manifest) != pins(cases),
      do: raise("layout corpus or Elixir reference changed")

    cases
  end
end
