defmodule Ternlo.WebModulesTest do
  use ExUnit.Case

  for scenario <- [[], ["reject"], ["collision"]] do
    test "checked Web modules #{inspect(scenario)}" do
      args = [
        "-pa",
        Application.app_dir(:ternlo, "ebin"),
        "ops/hosts/web_modules_test.exs" | unquote(scenario)
      ]

      {log, status} = System.cmd("elixir", args, stderr_to_stdout: true)
      assert status == 0, log
      assert log =~ "1 passed", log
    end
  end
end
