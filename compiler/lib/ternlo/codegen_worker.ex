defmodule Ternlo.CodegenWorker do
  @moduledoc false
  use GenServer

  def with_worker(fun) do
    {:ok, pid} = GenServer.start_link(__MODULE__, nil)

    try do
      fun.(pid)
    after
      :ok = GenServer.call(pid, :shutdown, 10_000)
    end
  end

  def compile(pid, data), do: GenServer.call(pid, {:compile, data}, 35_000)

  def init(nil) do
    launcher = System.find_executable("escript") || raise "missing escript"
    script = Application.app_dir(:ternlo, "priv/compile.escript")

    port =
      Port.open({:spawn_executable, launcher}, [
        :binary,
        :exit_status,
        :use_stdio,
        {:packet, 4},
        args: [script, "session"],
        env:
          Enum.map(Ternlo.Backend.clean_env(), fn {key, nil} ->
            {String.to_charlist(key), false}
          end),
        cd: Path.dirname(script)
      ])

    receive do
      {^port, {:data, "ready"}} -> {:ok, port}
      {^port, {:exit_status, _}} -> {:stop, :worker_start_failed}
    after
      10_000 -> {:stop, :worker_start_timeout}
    end
  end

  def handle_call(:shutdown, _, :retired), do: {:stop, :normal, :ok, :retired}
  def handle_call({:compile, _}, _, :retired), do: {:reply, :failed, :retired}

  def handle_call({:compile, data}, _, port) do
    true = Port.command(port, data)

    receive do
      {^port, {:data, <<"FOR1", _::32, "BEAM", _::binary>> = beam}} ->
        {:reply, {:ok, beam}, port}

      {^port, {:data, _}} ->
        retire(port)

      {^port, {:exit_status, _}} ->
        {:reply, :failed, :retired}
    after
      30_000 -> retire(port)
    end
  end

  def handle_call(:shutdown, _, port) do
    true = Port.command(port, "quit")

    receive do
      {^port, {:exit_status, 0}} -> {:stop, :normal, :ok, port}
      {^port, {:exit_status, _}} -> {:stop, :shutdown_failed, port}
    after
      5_000 -> {:stop, :shutdown_timeout, port}
    end
  end

  defp retire(port) do
    Port.close(port)
    {:reply, :failed, :retired}
  end

  def handle_info({port, {:exit_status, _}}, port), do: {:stop, :worker_lost, port}
end
