# Run each mutation in its own disposable Mix process. No edited source or
# replacement module is written to disk or passed to the OTP execution probe.
Code.require_file("compare_generated.exs", __DIR__)

defmodule Mutations do
  alias CompareGenerated, as: Probe
  alias Conformance, as: C

  defp replace_once(path, original, changed) do
    [before, after_text] = String.split(File.read!(path), original)
    Code.compiler_options(ignore_module_conflict: true)
    Code.compile_string(before <> changed <> after_text, path)
  end

  defp accepted_invalid?(term) do
    String.contains?(C.render(term), "true") and
      match?({:ok, _}, Ternlo.check(Probe.source(term)))
  end

  defp reordered?(term) do
    {:ok, ir} = Ternlo.lower(Probe.source(term))
    Probe.observe(ir) != C.eval(term)
  end

  def run("checker") do
    input = {{true, 1}, {0, 0}}
    false = accepted_invalid?(input)

    replace_once(
      "lib/ternlo/checker/types.ex",
      "case {left, right} do",
      ~s(case {left, right} do\n      {"Int", "Bool"} -> s)
    )

    true = C.shrink(input, &accepted_invalid?/1)
    IO.puts("checker mutant detected and reduced to true")
  end

  def run("lowering") do
    input = {{{0, 0}, {0, 1}}, 2}
    false = reordered?(input)
    replace_once("lib/ternlo/ir.ex", "Enum.reverse(bindings, [result])", "bindings ++ [result]")
    {{0, 0}, {0, 1}} = C.shrink(input, &reordered?/1)
    IO.puts("lowering mutant detected and reduced to delta(delta(0, 0), delta(0, 1))")
  end
end

[which] = System.argv()
Mutations.run(which)
