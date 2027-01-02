defmodule Ternlo.AuthorityTransferTest do
  use ExUnit.Case
  alias Ternlo.{BootstrapLexer, Project, VM}

  @helper """
  module delivery
  pub fn write(g: Grants) -> Unit ! CallError { g.output.line("accepted")? }
  """

  @app """
  module client
  import delivery
  pub fn main(g: Grants) -> Unit ! CallError { delivery.write(g)? }
  """

  defp sources(app), do: %{"app" => app, "helper" => @helper}

  test "checking an imported call requires an effectful caller and an explicit grant" do
    cases = [
      {@app, :ok},
      {String.replace(@app, "pub fn", "pub pure fn"), "E2001"},
      {String.replace(@app, "write(g)", "write(g.output)"), "E1001"},
      {String.replace(@app, "write(g)", "write()"), "E1003"},
      {String.replace(@app, "delivery.write(g)?", "let _ = delivery.write(g)\n()"), "E3001"}
    ]

    for mode <- ["elixir", "ternlo"] do
      BootstrapLexer.with_lexer(mode, fn ->
        for {app, expected} <- cases do
          case Project.check(sources(app)) do
            {:ok, _} ->
              assert expected == :ok

            {:error, "app", [d]} ->
              assert d.code == expected, inspect(d)
              {d.code, d.start, d.stop, d.line, d.column}
          end
        end
      end)
    end
    |> then(fn [a, b] -> assert a == b end)

    refute :code.is_loaded(:delivery)
    refute :code.is_loaded(:client)
  end

  test "launcher requires both scopes before forwarding output" do
    assert {:ok, entries} = Project.check(sources(@app))
    assert {:ok, modules} = Project.compile(entries)

    for scopes <- [[], ["supervisor"], ["output"]] do
      assert {"Grant denied\n", 1} = VM.run(modules, scopes)
    end

    assert {"accepted\n", 0} = VM.run(modules, ["supervisor", "output"])
  end
end
