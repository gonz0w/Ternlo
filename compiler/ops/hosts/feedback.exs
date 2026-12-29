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

  defp transition(:handler, {:ok, _, _, _} = reply, s), do: finish(s, reply)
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
          else: finish(next, :saved)
    end
  end

  defp transition(_, _, s), do: {:noreply, s}

  defp reserve(%{record: :unused} = s) do
    send(s.gate, {:prepare, s.active.id})

    {:noreply,
     %{s | record: :pending, attempts: s.attempts + 1, active: %{s.active | phase: :pending}}}
  end

  defp reserve(%{record: {:committed, @key, @text}} = s), do: finish(s, :saved)
  defp reserve(s), do: finish(s, {403, "Request failed"})

  defp finish(s, result) do
    record = if s.record == :pending, do: :cancelled, else: s.record
    send(s.gate, {:terminal, s.active.id, result})
    {:noreply, %{s | active: %{s.active | phase: :finished}, record: record}}
  end
end

defmodule Ternlo.Feedback do
  @moduledoc "Synthetic test harness. Supervises a disposable board across synthetic requests."
  use GenServer
  alias Ternlo.Feedback.Board

  def start_link(root, selection, adapter, observer) do
    with {:ok, run} <- Ternlo.BrowserContract.load_feedback(root, selection, adapter) do
      GenServer.start_link(__MODULE__, {run, observer})
    end
  end

  def submit(gate, request, mode \\ :run, ms \\ 2000) when ms in 1..2000,
    do: GenServer.call(gate, {:submit, request, mode, now() + ms})

  # The connection owns this reservation, including time spent reading. Only
  # that process may supply the parsed request, once, with the original serial.
  def reserve(gate, serial, until, mode),
    do: GenServer.call(gate, {:reserve, serial, until, mode})

  def dispatch(gate, id, request), do: GenServer.call(gate, {:dispatch, id, request})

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

  def handle_call(
        {:dispatch, id, %{serial: serial} = request},
        {pid, _},
        %{job: %{phase: :reading, id: id, connection: pid, serial: serial}} = s
      ) do
    if now() < s.job.until do
      {:reply, :ok, begin_request(s, request)}
    else
      {:reply, {:error, :expired}, s}
    end
  end

  def handle_call({:dispatch, _, _}, _, s), do: {:reply, {:error, :closed}, s}
  def handle_call(_, _, %{job: job} = s) when job != nil, do: {:reply, {:error, :busy}, s}

  def handle_call({:reserve, serial, until, mode}, {pid, _}, s) do
    if (until - now()) in 1..2000 do
      job = admission(pid, serial, until, mode)
      send(s.observer, {:reserved, job.id, serial, until, pid})
      {:reply, {:ok, job.id}, %{s | job: %{job | connection: pid}}}
    else
      {:reply, {:error, :expired}, s}
    end
  end

  def handle_call({:submit, request, mode, until}, {caller, _}, s) do
    serial = System.unique_integer([:positive, :monotonic])
    job = admission(caller, serial, until, mode)
    {:reply, {:ok, job.id}, begin_request(%{s | job: job}, Map.put(request, :serial, serial))}
  end

  defp admission(caller, serial, until, mode) do
    id = make_ref()

    %{
      id: id,
      serial: serial,
      until: until,
      mode: mode,
      phase: :reading,
      connection: nil,
      monitor: Process.monitor(caller),
      timer: Process.send_after(self(), {:expire, id}, until, abs: true),
      watch: nil,
      cancelled: false,
      result: nil,
      drained: false
    }
  end

  defp begin_request(s, request) do
    job = Map.merge(s.job, %{request: request, phase: :handler})
    GenServer.cast(s.board, {:admit, Map.take(job, [:id, :request, :until, :mode, :phase])})
    start_worker(%{s | job: job}, :handler)
  end

  def handle_cast(:revoke, s) do
    if s.board, do: GenServer.cast(s.board, :revoke)
    {:noreply, s}
  end

  def handle_cast({:cancel, id}, %{job: %{id: id, phase: :handler}} = s), do: cancel_job(s)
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

  def handle_info({:DOWN, m, :process, _, _}, %{job: %{monitor: m, phase: phase}} = s)
      when phase in [:reading, :output], do: release(s)

  def handle_info({:DOWN, m, :process, _, _}, %{job: %{monitor: m} = j} = s),
    do: cancel_job(%{s | job: %{j | monitor: nil}})

  def handle_info({:expire, id}, %{job: %{id: id, phase: phase} = j} = s)
      when phase in [:reading, :output] do
    Process.exit(j.connection, :kill)
    {:noreply, s}
  end

  def handle_info({:expire, id}, %{job: %{id: id}} = s), do: cancel_job(s)
  # An expired watchdog may already be queued when the acknowledgement
  # cancels it. It has no authority over the output phase.
  def handle_info({:timeout, id}, %{job: %{id: id, phase: :handler, watch: timer}} = s)
      when is_reference(timer), do: fail(s, :cleanup_timeout)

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

  def handle_info({:ack, id}, %{job: %{id: id, phase: :handler, drained: true} = j} = s) do
    Process.cancel_timer(j.watch)
    result = if j.cancelled or now() >= j.until, do: :silent, else: j.result

    cond do
      is_nil(j.connection) ->
        if j.monitor, do: Process.demonitor(j.monitor, [:flush])
        Process.cancel_timer(j.timer)
        send(s.observer, {:cleaned, id, offline(result)})
        {:noreply, %{s | job: nil}}

      is_nil(j.monitor) ->
        release(s)

      true ->
        send(j.connection, {{j.connection, 1}, {:feedback, id, result}})
        send(s.observer, {:output, id})
        {:noreply, %{s | job: %{j | phase: :output, result: result}}}
    end
  end

  def handle_info(_, s), do: {:noreply, s}

  defp release(%{job: j} = s) do
    Process.cancel_timer(j.timer)
    outcome = if j.phase == :output and j.result != :silent, do: :finished, else: :silent
    send(s.observer, {:released, j.id, outcome})
    {:noreply, %{s | job: nil}}
  end

  defp offline(:saved), do: {303, "/greeting"}
  defp offline({:ok, 204, _, :Empty}), do: {204, ""}
  defp offline({:ok, code, _, {_, body}}), do: {code, body}
  defp offline(result), do: result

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
    if s.job && s.job.connection, do: Process.exit(s.job.connection, :kill)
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
