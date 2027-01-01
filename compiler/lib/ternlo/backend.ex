defmodule Ternlo.Backend do
  @moduledoc "Compile a typed module in a separate OTP process, without loading its BEAM."
  alias Ternlo.{Diagnostic, Forms}

  def clean_env do
    for key <- ~w(ERL_COMPILER_OPTIONS ERL_AFLAGS ERL_FLAGS ERL_ZFLAGS ERL_LIBS ERL_PATH),
        do: {key, nil}
  end

  def compile(ir, cache \\ nil, pid \\ nil) do
    if launcher = System.find_executable("escript") do
      forms = Forms.module(ir)
      data = :erlang.term_to_binary(forms)

      cond do
        byte_size(data) > 16_777_216 ->
          error("generated forms exceed 16 MiB")

        is_pid(pid) ->
          case Ternlo.CodegenWorker.compile(pid, data) do
            {:ok, beam} -> {:ok, beam}
            :failed -> error("isolated OTP worker retired")
          end

        true ->
          worker = Application.app_dir(:ternlo, "priv/compile.escript")
          Ternlo.BuildCache.fetch(cache, data, fn -> run(launcher, worker, data) end)
      end
    else
      error("OTP escript executable not found")
    end
  end

  defp run(launcher, worker, data) do
    id = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    dir = Path.join(System.tmp_dir!(), "ternlo-" <> id)
    File.mkdir!(dir)

    try do
      File.chmod!(dir, 0o700)
      input = Path.join(dir, "forms")
      output = Path.join(dir, "artifact")
      File.write!(input, data)

      case System.cmd(launcher, [worker, input, output],
             cd: dir,
             env: clean_env(),
             stderr_to_stdout: true
           ) do
        {_, 0} -> {:ok, File.read!(output)}
        {message, _} -> error("OTP compilation failed: " <> String.slice(message, 0, 1000))
      end
    after
      File.rm_rf!(dir)
    end
  rescue
    e in [File.Error, ErlangError] -> error(Exception.message(e))
  end

  defp error(message),
    do:
      {:error,
       [%Diagnostic{code: "B1002", message: message, start: 0, stop: 0, line: 1, column: 1}]}
end
