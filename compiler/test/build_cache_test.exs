defmodule Ternlo.BuildCacheTest do
  use ExUnit.Case
  alias Ternlo.{BuildCache, Project}

  @tag :tmp_dir
  test "incremental codegen checks edited inputs and repairs corrupt entries", %{tmp_dir: dir} do
    a = "module alpha\npub pure fn value() -> Int { 1 }\n"
    b = "module beta\nimport alpha\npub pure fn twice() -> Int { alpha.value() * 2 }\n"
    check = fn src -> Project.check(%{"a" => src, "b" => b}) end
    {:ok, entries} = check.(a)
    {:ok, reference} = Project.compile(entries, :build, jobs: 1)

    build = fn modules ->
      cache = BuildCache.open(dir)
      {:ok, result} = Project.compile(modules, :build, jobs: 2, cache: cache)
      {Enum.map(result, & &1.beam), BuildCache.stats(cache)}
    end

    expected = Enum.map(reference, & &1.beam)
    assert {^expected, %{misses: 2, hits: 0}} = build.(entries)
    assert {^expected, %{misses: 0, hits: 2}} = build.(entries)
    File.write!(Path.join(dir, hd(File.ls!(dir))), "corrupt")
    assert {^expected, %{misses: 1, hits: 1}} = build.(entries)
    {:ok, new} = check.(String.replace(a, "1", "2"))
    assert {changed, %{misses: 1, hits: 1}} = build.(new)
    refute changed == expected
    assert {:error, "b", _} = check.(String.replace(a, "Int { 1 }", "Bool { true }"))
    assert_raise Mix.Error, fn -> Project.compile(entries, :build, jobs: 0) end
  end
end
