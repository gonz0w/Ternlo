defmodule Ternlo.FeedbackTest do
  use ExUnit.Case
  @moduletag :tmp_dir

  for scenario <-
        ~w(reconcile success stale worker combined suspended guards ordering cleanup expiry postexpiry loss stalled shutdown) do
    test "offline feedback #{scenario}", %{tmp_dir: dir} do
      args = [
        "-pa",
        Application.app_dir(:ternlo, "ebin"),
        "ops/hosts/feedback_test.exs",
        unquote(scenario),
        dir
      ]

      {log, status} = System.cmd("elixir", args, stderr_to_stdout: true)
      assert status == 0, log
      assert log =~ "1 passed", log
    end
  end
end
