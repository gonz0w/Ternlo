defmodule Ternlo.PreviewTest do
  use ExUnit.Case
  alias Ternlo.{Analysis, Editor, Preview}
  @rest Path.expand("../../examples/rest", __DIR__)
  @reading "web.validation.reading"
  @moduletag :tmp_dir

  defp edit(root, path, token, replacement) do
    source = File.read!(Path.join(root, path))
    {start, size} = :binary.match(source, token)
    range = Editor.range(source, start, start + size) |> JSON.encode!() |> JSON.decode!()
    %{"path" => path, "range" => range, "text" => replacement}
  end

  defp request(id, edits), do: %{"schema" => 1, "snapshot" => id, "edits" => edits}

  test "multi-file rename and broken call leave disk unchanged", %{tmp_dir: dir} do
    File.cp_r!(@rest, dir)
    {:ok, i} = Analysis.open(dir)
    paths = ~w(src/app.ternlo src/tests.ternlo src/validation.ternlo)
    edits = for file <- paths, do: edit(dir, file, "reading(", "measure(")
    assert {0, r} = Preview.check(dir, request(i.snapshot, edits))
    assert r.valid and r.added == [] and r.removed == []
    assert Enum.any?(r.impacted, &(&1.id == "web.validation.measure"))
    assert Enum.any?(r.tests, &(&1.id == "web.tests.strict_json"))
    assert r.coverage == "partial"
    wrong = edit(dir, "src/validation.ternlo", "sequence: Int", "sequence: Int, extra: Int")
    assert {1, broken} = Preview.check(dir, request(i.snapshot, [wrong]))
    refute broken.valid
    assert [%{path: "src/app.ternlo", code: "E1003"} | _] = broken.added
    assert Enum.any?(broken.impacted, &(&1.id == @reading))

    assert [%{id: "web.tests.strict_json", via: @reading, evidence: %{path: "src/tests.ternlo"}}] =
             broken.tests

    assert Map.new(i.sources, fn {path, _} -> {path, File.read!(path)} end) == i.sources
  end

  test "reject stale, conflicting and out-of-root edits", %{tmp_dir: dir} do
    file = Path.join(dir, "a.ternlo")
    File.write!(file, "module preview_sample\npub fn main() -> Int { 1 / 0 }")
    {:ok, i} = Analysis.open(dir)
    edit = edit(dir, "a.ternlo", "main", "entry")
    overlap = edit(dir, "a.ternlo", "ain", "ame")

    for invalid <- [
          [edit, overlap],
          [edit, edit],
          [],
          [%{}],
          [%{edit | "path" => "../a.ternlo"}],
          [%{edit | "path" => file}],
          [%{edit | "path" => "new.ternlo"}],
          [put_in(edit, ["range", "end", "line"], 500)]
        ] do
      assert {2, _} = Preview.check(dir, request(i.snapshot, invalid))
    end

    assert {0, _} = Preview.check(dir, request(i.snapshot, [edit]))
    refute :code.is_loaded(:preview_sample)
    File.write!(file, "\n", [:append])
    assert {2, %{error: "stale"}} = Preview.check(dir, request(i.snapshot, [edit]))
    assert File.ls!(dir) == ["a.ternlo"]
  end

  test "follow multiple call edges and preserve evidence on both sides", %{tmp_dir: dir} do
    {:ok, i} = Analysis.open(@rest)
    edit = edit(@rest, "src/client.ternlo", "fn encode(", "fn encode( ")
    assert {0, r} = Preview.check(@rest, request(i.snapshot, [edit]))

    assert Enum.map(r.tests, &{&1.side, &1.id, &1.via}) == [
             {"base", "web.tests.reading_codec", "web.tests.round_trip"},
             {"candidate", "web.tests.reading_codec", "web.tests.round_trip"}
           ]

    assert Enum.any?(
             r.impacted,
             &(&1.id == "web.tests.round_trip" and &1.via == "web.client.encode")
           )

    assert {2, %{error: "package_preview_unsupported"}} =
             Preview.check(@rest <> "-packages", request(i.snapshot, [edit]))

    File.write!(Path.join(dir, "bad.ternlo"), "module bad\nfn broken(")
    assert {1, %{error: "rejected"}} = Preview.check(dir, request(i.snapshot, [edit]))
  end

  test "refuse symlink sources", %{tmp_dir: dir} do
    root = Path.join(dir, "root")
    File.mkdir!(root)
    file = Path.join(dir, "outside.ternlo")
    File.write!(file, "module demo\nfn f() { () }")
    File.ln_s!(file, Path.join(root, "link.ternlo"))
    {:ok, i} = Analysis.open(root)
    edit = edit(root, "link.ternlo", "f()", "g()")
    assert {2, _} = Preview.check(root, request(i.snapshot, [edit]))
  end

  test "validate UTF-16 boundaries and apply all offsets against original", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "a.ternlo"), "module demo\nfn f() { \"😀\" }")
    {:ok, i} = Analysis.open(dir)
    e = edit(dir, "a.ternlo", "😀", "🐈")
    other = edit(dir, "a.ternlo", "f()", "longer()")
    assert {0, _} = Preview.check(dir, request(i.snapshot, [other, e]))
    split = update_in(e, ["range", "start", "character"], &(&1 + 1))
    assert {2, _} = Preview.check(dir, request(i.snapshot, [split]))
    assert {2, _} = Preview.check(dir, request(i.snapshot, [e]) |> Map.put("schema", 2))
  end
end
