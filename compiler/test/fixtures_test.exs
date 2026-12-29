defmodule Ternlo.FixturesTest do
  use ExUnit.Case, async: true
  @root Path.expand("../../fixtures/v1", __DIR__)
  @external_resource Path.join(@root, "cases.tsv")
  @cases File.read!(Path.join(@root, "cases.tsv"))
         |> String.split("\n", trim: true)
         |> Enum.map(&String.split(&1, "\t"))

  test "every fixture is indexed exactly once" do
    files =
      Path.wildcard(Path.join(@root, "*/*.ternlo")) |> Enum.map(&Path.relative_to(&1, @root))

    assert Enum.sort(files) == Enum.sort(Enum.map(@cases, &hd/1))
  end

  test "fixture grammar references exist" do
    grammar = File.read!("../design/grammar.md")

    for [_, rules, _, _, _] <- @cases, rule <- String.split(rules, ",") do
      assert String.contains?(grammar, "\n#{rule} = ")
    end
  end

  for [path, rule, code, line, col] <- @cases do
    test "#{path} (#{rule})" do
      source = File.read!(Path.join(@root, unquote(path)))

      case unquote(code) do
        "ok" ->
          assert {:ok, %Ternlo.Node{kind: :module}} = Ternlo.parse(source)

        expected ->
          assert {:error, [error | _]} = Ternlo.parse(source)
          assert error.code == expected

          assert {to_string(error.line), to_string(error.column)} == {unquote(line), unquote(col)}
      end
    end
  end
end
