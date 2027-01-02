Code.require_file("conformance.exs", __DIR__)
ExUnit.start()

defmodule CorpusTest do
  use ExUnit.Case
  alias Conformance, as: C

  test "the seed reproduces the same bounded checks and single edit" do
    corpus = C.corpus(204)
    assert corpus == C.corpus(204)
    refute corpus == C.corpus(205)
    assert length(corpus) == 12

    for {good, bad} <- corpus do
      assert is_integer(elem(C.eval(good), 0))
      assert length(Regex.scan(~r/true/, C.render(bad))) == 1
      assert C.render(bad) == String.replace(C.render(good), ~r/[0-9]+/, "true", global: false)
    end
  end

  test "the expression oracle tracks exclusive byte offsets" do
    assert C.tokens({3, true}, 7) == [
             {:name, "delta", 7, 12},
             {:symbol, "(", 12, 13},
             {:int, "3", 13, 14},
             {:symbol, ",", 14, 15},
             {:keyword, "true", 16, 20},
             {:symbol, ")", 20, 21}
           ]
  end

  test "shrinking preserves the failure predicate and stops at a local minimum" do
    failure = fn term -> String.contains?(C.render(term), "true") end
    assert C.shrink({{true, 5}, 9}, failure) == true
    assert_raise ArgumentError, fn -> C.shrink(1, failure) end
  end
end
