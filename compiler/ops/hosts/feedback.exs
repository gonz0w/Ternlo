defmodule Ternlo.Feedback.Board do
  @moduledoc false
  use GenServer

  # One preloaded synthetic form. The identity never comes from a handler.
  @key {:member_a, :greeting_board, :form_a}
  @text "Good morning"
  @headers %{
    "origin" => "https://example.test",
    "cookie" => "session=member-a",
    "content-type" => "application/x-www-form-urlencoded"
  }

  def init(gate) do
    {:ok, %{gate: gate, active: nil, allowed: true, record: :unused, attempts: 0, board: []}}
  end

  # Exact fixture vocabulary. No generic session provider or URL parser.
  defp bind(
         %{
           method: "POST",
           path: "/feedback",
           query: nil,
           selected: headers,
           body: body,
           declared: n
         } = request,
         true
       )
       when n == byte_size(body) do
    cond do
      not Ternlo.BrowserContract.valid_envelope?(request) or Map.new(headers) != @headers ->
        {:error, 403}

      body in ["csrf=proof-a&message=Good+morning", "csrf=proof-a&message=Good%20morning"] ->
        {:ok, @key, @text}

      body == "csrf=proof-a&message=" ->
        {:error, 422}

      not String.starts_with?(body, "csrf=proof-a&") ->
        {:error, 403}

      true ->
        {:error, 400}
    end
  end

  defp bind(_, _), do: {:error, 403}

  def handle_call(:snapshot, _, s), do: {:reply, Map.take(s, [:record, :attempts, :board]), s}

  def handle_call({:lookup, request}, _, s) do
    outcome =
      case {bind(request, s.allowed), s.record} do
        {{:ok, @key, @text}, {:committed, @key, @text}} -> :committed
        {{:ok, @key, @text}, record} -> record
        _ -> :denied
      end

    {:reply, outcome, s}
  end

  def handle_cast(:revoke, s), do: {:noreply, %{s | allowed: false}}
  def handle_cast({:admit, job}, %{active: nil} = s), do: {:noreply, %{s | active: job}}

  def handle_cast({:drained, id}, %{active: %{id: id, phase: :finished} = j} = s) do
    unless j.mode == :hold_cleanup, do: send(s.gate, {:ack, id})
    {:noreply, %{s | active: nil}}
  end

  def handle_cast({:event, id, event}, %{active: %{id: id} = j} = s) do
    cond do
      j.phase == :finished -> {:noreply, s}
      event == :cancel or System.monotonic_time(:millisecond) >= j.until -> finish(s, :silent)
      event == :worker_lost -> finish(s, {500, "Request failed"})
      true -> transition(j.phase, event, s)
    end
  end

  def handle_cast(_, s), do: {:noreply, s}

  defp transition(:handler, {:submit, text}, s) do
    case bind(s.active.request, s.allowed) do
      {:error, status} -> finish(s, {status, "Request failed"})
      {:ok, @key, ^text} -> reserve(s)
      _ -> finish(s, {403, "Request failed"})
    end
  end

  defp transition(:handler, {:ok, code, _, {_, body}}, s), do: finish(s, {code, body})
  defp transition(:handler, {:ok, 204, _, :Empty}, s), do: finish(s, {204, ""})
  defp transition(:handler, :no_reply, s), do: finish(s, :silent)

  defp transition(:handler, {:error, reason}, s) when reason in [:input, :invalid_request],
    do: finish(s, {400, "Request failed"})

  defp transition(:handler, _, s), do: finish(s, {500, "Request failed"})

  # The owner is the sole writer. No call, wait or barrier between the final
  # check and the single state change containing both append and receipt.
  defp transition(:pending, :prepared, %{record: :pending} = s) do
    cond do
      not s.allowed ->
        finish(s, {403, "Request failed"})

      System.monotonic_time(:millisecond) >= s.active.until ->
        finish(s, :silent)

      true ->
        next = %{
          s
          | record: {:committed, @key, @text},
            board: [@text | s.board],
            active: %{s.active | phase: :committed}
        }

        send(s.gate, {:committed, s.active.id})

        if s.active.mode == :after_commit,
          do: {:noreply, next},
          else: finish(next, {303, "/greeting"})
    end
  end

  defp transition(_, _, s), do: {:noreply, s}

  defp reserve(%{record: :unused} = s) do
    send(s.gate, {:prepare, s.active.id})

    {:noreply,
     %{s | record: :pending, attempts: s.attempts + 1, active: %{s.active | phase: :pending}}}
  end

  defp reserve(%{record: {:committed, @key, @text}} = s), do: finish(s, {303, "/greeting"})
  defp reserve(s), do: finish(s, {403, "Request failed"})

  defp finish(s, result) do
    record = if s.record == :pending, do: :cancelled, else: s.record
    send(s.gate, {:terminal, s.active.id, result})
    {:noreply, %{s | active: %{s.active | phase: :finished}, record: record}}
  end
end

defmodule Ternlo.Feedback do
  @moduledoc "Offline test harness. Supervises a disposable board across synthetic requests."
  use GenServer
  alias Ternlo.Feedback.Board

  def start_link(root, selection, adapter, observer) do
    with {:ok, run} <- Ternlo.BrowserContract.load_feedback(root, selection, adapter) do
      GenServer.start_link(__MODULE__, {run, observer})
    end
  end

  def submit(gate, request, mode \\ :run, ms \\ 2000) when ms in 1..2000,
    do: GenServer.call(gate, {:submit, request, mode, now() + ms})

  def owner(gate), do: GenServer.call(gate, :owner)

  def lookup(gate, request) do
    case owner(gate) do
      nil -> :unknown
      pid -> GenServer.call(pid, {:lookup, request})
    end
  catch
    :exit, _ -> :unknown
  end

  def snapshot(gate), do: GenServer.call(owner(gate), :snapshot)
  def revoke(gate), do: GenServer.cast(gate, :revoke)
  def cancel(gate, id), do: GenServer.cast(gate, {:cancel, id})
  defp now, do: System.monotonic_time(:millisecond)

  def init({run, observer}) do
    Process.flag(:trap_exit, true)
    {:ok, board} = GenServer.start_link(Board, self())
    {:ok, %{board: board, observer: observer, run: run, job: nil, workers: %{}, failure: nil}}
  end

  # A normal gate exit does not kill linked helpers. Reap the entire
  # disposable fixture even if an assertion stops a scenario at a barrier.
  def terminate(_, s) do
    until = now() + 500

    monitors =
      for pid <- [s.board | Map.keys(s.workers)], is_pid(pid) do
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)
        ref
      end

    for ref <- monitors do
      receive do
        {:DOWN, ^ref, :process, _, _} -> :ok
      after
        max(0, until - now()) -> exit(:cleanup_timeout)
      end
    end

    :ok
  end

  def handle_call(:owner, _, s), do: {:reply, if(s.failure, do: nil, else: s.board), s}

  def handle_call(_, _, %{failure: reason} = s) when reason != nil,
    do: {:reply, {:error, :closed}, s}

  def handle_call(_, _, %{job: job} = s) when job != nil, do: {:reply, {:error, :busy}, s}

  def handle_call({:submit, request, mode, until}, {caller, _}, s) do
    id = make_ref()
    request = Map.put(request, :serial, System.unique_integer([:positive, :monotonic]))
    job = %{id: id, request: request, until: until, phase: :handler, mode: mode}
    GenServer.cast(s.board, {:admit, job})
    timer = Process.send_after(self(), {:expire, id}, until, abs: true)

    active =
      Map.merge(job, %{
        monitor: Process.monitor(caller),
        timer: timer,
        watch: nil,
        cancelled: false,
        result: nil,
        drained: false
      })

    next = %{s | job: active}
    {:reply, {:ok, id}, start_worker(next, :handler)}
  end

  def handle_cast(:revoke, s) do
    if s.board, do: GenServer.cast(s.board, :revoke)
    {:noreply, s}
  end

  def handle_cast({:cancel, id}, %{job: %{id: id}} = s), do: cancel_job(s)
  def handle_cast(_, s), do: {:noreply, s}

  defp start_worker(%{job: job, run: run, observer: observer} = s, kind) do
    gate = self()

    pid =
      spawn_link(fn ->
        receive do
          :start -> :ok
        end

        if {kind, job.mode} in [{:handler, :before_dispatch}, {:prepare, :before_commit}] do
          send(observer, {:ready, job.id, self()})

          receive do
            :continue -> :ok
          end
        end

        result =
          cond do
            now() >= job.until ->
              :cancel

            kind == :prepare ->
              :prepared

            true ->
              run.(Map.put(job.request, :remaining_ms, job.until - now()), job.until, observer)
          end

        send(gate, {:done, job.id, self(), result})
      end)

    next = %{s | workers: Map.put(s.workers, pid, :running)}
    send(pid, :start)
    next
  end

  def handle_info({:EXIT, board, _}, %{board: board} = s),
    do: fail(%{s | board: nil}, :owner_lost)

  def handle_info({:EXIT, pid, _}, %{workers: workers} = s) when is_map_key(workers, pid) do
    {status, workers} = Map.pop(workers, pid)

    next = %{s | workers: workers}

    if status == :running and !s.failure and !s.job.result and !s.job.cancelled do
      event(s, :worker_lost)
      drain(%{next | job: watch(s.job)})
    else
      drain(next)
    end
  end

  def handle_info(_, %{failure: reason} = s) when reason != nil, do: {:noreply, s}
  def handle_info({:DOWN, m, :process, _, _}, %{job: %{monitor: m}} = s), do: cancel_job(s)
  def handle_info({:expire, id}, %{job: %{id: id}} = s), do: cancel_job(s)
  def handle_info({:timeout, id}, %{job: %{id: id}} = s), do: fail(s, :cleanup_timeout)

  def handle_info({:done, id, pid, result}, %{job: %{id: id} = j, workers: workers} = s) do
    if workers[pid] == :running and !j.result and !j.cancelled do
      event(s, result)
      {:noreply, %{s | workers: Map.put(workers, pid, :done)}}
    else
      {:noreply, s}
    end
  end

  def handle_info({:prepare, id}, %{job: %{id: id, cancelled: false}} = s),
    do: {:noreply, start_worker(s, :prepare)}

  def handle_info({:committed, id}, %{job: %{id: id}} = s) do
    send(s.observer, {:committed, id})
    {:noreply, s}
  end

  def handle_info({:terminal, id, result}, %{job: %{id: id, result: nil}} = s) do
    stop_workers(s)
    drain(%{s | job: watch(%{s.job | result: result})})
  end

  def handle_info({:ack, id}, %{job: %{id: id, drained: true} = j} = s) do
    Process.demonitor(j.monitor, [:flush])
    Process.cancel_timer(j.timer)
    Process.cancel_timer(j.watch)
    result = if j.cancelled or now() >= j.until, do: :silent, else: j.result
    send(s.observer, {:cleaned, id, result})
    {:noreply, %{s | job: nil}}
  end

  def handle_info(_, s), do: {:noreply, s}

  defp event(s, event), do: GenServer.cast(s.board, {:event, s.job.id, event})
  defp stop_workers(s), do: Enum.each(Map.keys(s.workers), &Process.exit(&1, :kill))

  defp watch(%{watch: nil} = job),
    do: %{job | watch: Process.send_after(self(), {:timeout, job.id}, 500)}

  defp watch(job), do: job

  defp cancel_job(s) do
    event(s, :cancel)
    stop_workers(s)
    {:noreply, %{s | job: watch(%{s.job | cancelled: true})}}
  end

  defp fail(s, reason) do
    stop_workers(s)
    if s.board, do: Process.exit(s.board, :kill)
    drain(%{s | failure: s.failure || reason})
  end

  defp drain(%{workers: w} = s) when map_size(w) > 0, do: {:noreply, s}

  defp drain(%{failure: reason} = s) when reason != nil do
    if s.job && !s.board, do: send(s.observer, {:failed, s.job.id, reason})
    {:noreply, if(s.board, do: s, else: %{s | job: nil})}
  end

  defp drain(%{job: %{result: result, drained: false} = j} = s) when result != nil do
    send(s.observer, {:drained, j.id})
    GenServer.cast(s.board, {:drained, j.id})
    {:noreply, %{s | job: %{j | drained: true}}}
  end

  defp drain(s), do: {:noreply, s}
end
