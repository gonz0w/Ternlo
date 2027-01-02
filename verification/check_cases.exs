defmodule CheckCases do
  @source "module probe\n"
  @support "module helper\npub pure fn same(x: Bool) -> Bool { x }\n"

  defp fixed do
    [
      {"identity", "import helper\npub pure fn f(x: Bool) -> Bool { helper.same(x) }", :ok},
      {"wrong argument", "import helper\npub pure fn f() -> Bool { helper.same(1) }",
       {"E1001", 65, 66}},
      {"missing import", "import absent\npub pure fn f() -> Bool { true }", {"E4001", 13, 26}},
      {"shadow", "fn f(x: Bool) -> Bool { let x = true\nx }", {"E1002", 41, 42}},
      {"partial wildcard",
       "type Boxed { Empty, Full(Bool) }\nfn f(x: Boxed) -> Bool { match x { Empty => false, _ => true } }",
       {"E2041", 71, 108}},
      {"constructor", "fn f(x: Bool) -> Option<Bool> { Some(x) }", :ok},
      {"local application", "fn f(x: Bool) -> Bool { let same = y => y\nsame(x) }", :ok}
    ]
  end

  defp generated(line) do
    [witness, encoded] = String.split(line, ":")
    patterns = String.split(encoded, ";")
    prefix = "fn f(x: Option<Bool>) -> Bool { "
    arms = Enum.map_join(patterns, ", ", &"#{&1} => true")
    expr = "match x { #{arms} }"
    start = byte_size(@source <> prefix)

    expected =
      if witness == "ok" do
        :ok
      else
        # Replay a missing value independently against this finite pattern set.
        unless witness in ["None", "Some(false)", "Some(true)"] and
                 witness not in patterns and "_" not in patterns and
                 not (witness != "None" and "Some(_)" in patterns) do
          raise "invalid uncovered witness #{line}"
        end

        {"E2041", start, start + byte_size(expr)}
      end

    {line, prefix <> expr <> " }", expected}
  end

  defp check({name, text, expected}, lexer) do
    sources = %{"probe" => @source <> text, "helper" => @support}
    label = "#{lexer} #{name}"

    case {expected, Ternlo.Project.check(sources)} do
      {:ok, {:ok, _}} ->
        :ok

      {:ok, {:error, _, [d | _]}} ->
        raise "#{label} rejected valid program with #{d.code}"

      {_, {:ok, _}} ->
        raise "#{label} accepted invalid program"

      {{code, first, last}, {:error, "probe", [d | _]}} ->
        if d.code != code, do: raise("#{label} category #{d.code}, expected #{code}")

        if {d.start, d.stop} != {first, last},
          do: raise("#{label} span #{d.start}..#{d.stop}, expected #{first}..#{last}")
    end
  end

  def run(lines) do
    cases = fixed() ++ Enum.map(lines, &generated/1)

    for lexer <- ["elixir", "ternlo"] do
      Ternlo.BootstrapLexer.with_lexer(lexer, fn -> Enum.each(cases, &check(&1, lexer)) end)
      IO.puts("#{lexer} lexer + bootstrap checker matched #{length(cases)} cases")
    end
  end
end

CheckCases.run(System.argv())
