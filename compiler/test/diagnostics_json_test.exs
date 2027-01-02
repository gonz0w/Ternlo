defmodule Ternlo.DiagnosticsJSONTest do
  use ExUnit.Case
  alias Ternlo.{CheckReport, Editor}

  @moduletag :tmp_dir
  @rest Path.expand("../../examples/rest", __DIR__)

  test "reports success without loading code or running tests", %{tmp_dir: dir} do
    path = Path.join(dir, "sample.ternlo")
    File.write!(path, "module report_sample\npub fn main() -> Int { 1 / 0 }")
    assert {0, %{schema: 1, complete: true, diagnostics: []}} = CheckReport.check(dir)
    assert :code.is_loaded(:report_sample) == false
    assert File.ls!(dir) == ["sample.ternlo"]
    assert {0, _} = CheckReport.check(@rest)
  end

  test "Result rejection agrees with editor and explain", %{tmp_dir: dir} do
    source = """
    module report_sample
    type Problem { Failed }
    fn save() -> Unit ! Problem { () }
    fn f() { save()
    () }
    """

    file = Path.join(dir, "sample.ternlo")
    File.write!(file, source)
    assert {:error, [d]} = Ternlo.check(source)
    assert {1, %{complete: false, diagnostics: [error]}} = CheckReport.check(file)
    assert %{path: "sample.ternlo", code: "E3001", phase: "check", severity: "error"} = error
    assert error.range == Editor.diagnostic(source, d).range
    assert error.explanation == Ternlo.Help.explain("E3001")
    assert error.explain == ["ternlo", "explain", "E3001"]
    refute JSON.encode!(error) =~ dir
  end

  test "UTF-16 position after astral text and invalid input", %{tmp_dir: dir} do
    file = Path.join(dir, "broken.ternlo")
    File.write!(file, "module demo\nfn f() { \"😀\" $ }")
    assert {1, %{units: "utf-16", diagnostics: [error]}} = CheckReport.check(dir)
    assert error.phase == "parse"
    assert error.range.start == %{line: 1, character: 14}
    File.write!(file, <<255>>)
    assert {1, %{diagnostics: [%{code: "P0002", range: nil}]}} = CheckReport.check(dir)
    File.write!(file, "module demo\nfn bad(")
    assert {1, %{diagnostics: [%{phase: "parse"} | _]}} = CheckReport.check(dir)
  end

  test "package diagnostics retain their source without bypassing approvals", %{tmp_dir: dir} do
    File.cp_r!(@rest <> "-packages", dir)
    file = Path.join(dir, "src/app.ternlo")
    original = File.read!(file)
    File.write!(file, String.replace(original, "validate.reading", "validate.readin"))

    assert {1, %{diagnostics: [%{path: "src/app.ternlo", range: %{start: _}}]}} =
             CheckReport.check(dir)

    File.write!(file, original <> "\n")
    assert {2, _} = CheckReport.check(dir)
    refute Process.get({Ternlo.CLI, :capture})
  end

  test "malformed SQL configuration is an input failure", %{tmp_dir: dir} do
    File.cp_r!(@rest, dir)

    for bad <- ["{}", "{", ~s({"scope":["a","b"],"tables":null})] do
      File.write!(Path.join(dir, "sql/schema.json"), bad)
      assert {2, %{diagnostics: [%{code: "input_unavailable"}]}} = CheckReport.check(dir)
    end
  end

  test "input failures do not disclose the path", %{tmp_dir: dir} do
    assert {2, %{complete: false, diagnostics: [%{phase: "input"}]} = report} =
             CheckReport.check(Path.join(dir, "missing.ternlo"))

    refute JSON.encode!(report) =~ dir
  end
end
